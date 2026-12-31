#!/usr/bin/env bash
# record.sh — the onboarding record of a target repository (REQ-1034, AB#1042).
#
# THE PROBLEM. Onboarding used to copy `"governance": "adopting"` out of the
# gate.json template unless somebody asked for more. The rung a repository runs
# on was therefore whatever the template said, nobody could later tell whether
# an Operator had ever chosen it, and onboarding the same repository again could
# quietly hand it a different rung. REQ-1034 makes the rung a CHOICE the
# Operator makes with every rung's consequences in front of them, and makes
# that choice a record: which rung, who chose it, and when.
#
# THE RECORD. `.claude/onboarding.json` in the TARGET repository:
#   {
#     "schema":          "onboarding/v1",
#     "harness_release": "<the release tag of this harness, or, in a clone of it,
#                          git describe --tags --always>",
#     "governance":      { "rung": "<ungated|profile>",
#                          "chosen_by": "<the target repo's git user.name>",
#                          "chosen_at": "<UTC, YYYY-MM-DDThh:mm:ssZ>" },
#     "legacy":          [ ... ]
#   }
# `governance` is ABSENT until the Operator has chosen: an absent key is how the
# record says "undecided", and `show` reports exactly that. `legacy` is kept as
# it is found; filling it is a later Story's. No other key is accepted.
#
# `chosen_by` and `chosen_at` are SELF-ASSERTED LABELS, not proof. `chosen_by`
# is whatever git reports as user.name in the target repository — any scope,
# including the environment — and nothing here can tell an Operator who answered
# from an agent that ran this script unprompted. The record is a protected path
# reviewed with the declaration; that review, not the label, is the assurance.
#
# ORDER: CHECK -> DECLARE -> RECORD. The onboarding step (home/skills/
# onboard-project/SKILL.md § 2) runs `check`, then writes the declaration
# (gate.json, or none for `ungated`), then runs `set-rung`. `set-rung` refuses a
# rung the declaration does not already hold, so a declaration that is refused,
# blocked or abandoned never leaves a record running ahead of the posture.
# `check` also reports the refusals `set-rung` would add later (no git
# user.name, no usable work-item marker), so a declaration is not written ahead
# of a record that cannot follow it.
#
# The rules live here and not in skill prose:
#   * The rung must be in the resolver's vocabulary — `ungated` (R0, a repo
#     that declares no protected paths) or a profile scripts/governance-profile.sh
#     lists. The vocabulary is read from the resolver (`--with-vocabulary`),
#     never retyped here: a second copy stays green after the original changes
#     (AB#535).
#   * THE FLOOR is the highest level of the recorded rung and of what gate.json
#     enforces, each read in the WORK TREE and as COMMITTED. "Committed" is read
#     from every place the rung can still be found, not from HEAD alone: HEAD;
#     every ref (local branches, remote-tracking branches, tags — anything under
#     refs/ but refs/stash, refs/notes and refs/replace); the HEAD of every other
#     worktree; and every commit a ref or a HEAD was MOVED OFF, read from the
#     reflogs. EVERY reflog git keeps is read — the main worktree's HEAD, every
#     linked worktree's HEAD and every ref's — whichever worktree --repo names
#     (R8, SR-7), so the answer from a linked worktree is the main one's. "Moved
#     off" is a rule PER REF: a commit named in a ref's own reflog counts unless
#     it is that ref's current value or an ancestor of it, whatever else reaches
#     it — a stash, a detached HEAD on one, or a lowering committed on another
#     branch does not clear a commit this branch was reset off (SR-9). A
#     worktree's HEAD reflog is read against all the tips: a HEAD is wherever its
#     worktree stood, and a commit counts there unless some ref or HEAD reaches
#     it. Moving HEAD (an orphan or unborn branch,
#     a detached HEAD on an older commit, a replace ref), resetting a branch,
#     deleting one, unsetting origin/HEAD or fetching over a remote-tracking
#     branch therefore chooses no history for the floor to see: every git call
#     here ignores replace refs (GIT_NO_REPLACE_OBJECTS and `-c
#     core.useReplaceRefs=false` — the environment alone is overridden by a
#     repository's own setting on some older git), and the highest level over all
#     of those is the floor. The refusal names the ref that set it, or the commit
#     when no ref holds it. A commit a ref was only moved FORWARD from is not read
#     as moved: it is an ancestor of what the ref names now, and what is
#     committed since is what counts — a lowering made by a commit. A ref git
#     ignores as broken, or one that names an object it does not hold, is a
#     refusal: a ref that cannot be read hides what it holds; so is a graft
#     file (info/grafts), which rewrites parent links whatever
#     GIT_NO_REPLACE_OBJECTS says. A reflog that cannot be read is a refusal
#     too, never "nothing there" (SR-8): a reflog directory or file git cannot
#     open, a line that is not `<old> <new> ...`, an object a reflog names that
#     the repository does not hold, a word git says about a reflog, a question
#     git fails to answer. An unborn HEAD is
#     a repository with nothing committed only when it has no ref, no HEAD
#     reflog and no commit object at all (a brand-new repository); with any of
#     them, and nothing to read the floor from, it is a refusal (exit 1), and so
#     is a detached HEAD that is all there is to read.
#     WHAT THIS DOES NOT CLOSE. A session that rewrites or deletes every ref and
#     reflog that holds the rung (`git update-ref -d`, `git reflog expire
#     --expire=now --all`, `git gc --prune=now`, `core.logAllRefUpdates=false`
#     from the start, which keeps no reflog to read), that deletes a branch when
#     nothing else holds the commit (deleting a branch lowers nothing only while
#     something else still holds the commit — another ref, or a HEAD reflog that
#     no ref and no HEAD has since moved past: a HEAD reflog holds a commit only
#     until some ref or a HEAD, in any worktree, reaches a commit descending from
#     it, and the branch's own reflog goes with the branch; a stash is a commit,
#     so `git stash`, `git checkout --detach` on the stash and deleting the
#     branch lets the floor fall, and that counts as a lowering made by a
#     commit), that deletes a reflog or a ref's holder by another name (`git
#     worktree remove` or `git worktree prune`, which drop a linked worktree's
#     HEAD reflog; `git remote remove`, which drops a remote's tracking refs and
#     their reflogs; `git refs migrate --no-reflog`, which keeps none), that
#     replaces the .git directory (`mv .git aside; git init` is an empty
#     repository to this script), or that forges objects in the object store (git
#     does not re-hash what it reads: a blob or tree rewritten in place under its
#     own id reads as the committed one — the claim is "the objects git reads",
#     not "verified objects") can still lower the floor.
#     Git also expires a reflog entry by
#     itself (gc.reflogExpire, gc.reflogExpireUnreachable), and the hold ends
#     with it. The derived data git trusts on read — the commit-graph, the
#     multi-pack-index, pack bitmaps, reverse indexes — is not read at all (SR-10:
#     `_git_clean` switches each off), so a forged one is no route; a pack, its
#     .idx and a loose object are the object store itself. Nor is the caller's
#     environment: every GIT_* variable but git's configuration (GIT_CONFIG_*) and
#     GIT_EXEC_PATH is dropped, and the `-c` settings sit above that
#     configuration (SR-11). The reflogs of the reftable backend are read
#     through git, not as files: a ref's by the new value of each entry, the old
#     values and every HEAD's (an unborn HEAD's included) by `git rev-list
#     --reflog`, which cannot leave out refs/stash, so a stash whose tree holds a
#     higher rung holds the floor there; a repository with no reflog entry at all
#     (a brand-new one, or one that keeps none) has nothing to read there and is
#     not refused for it, while any other failure of that read still is.
#     ORIG_HEAD, MERGE_HEAD and the other pseudo-refs are not read: each is
#     overwritten by the next command and names a commit a reflog already does;
#     nor are the refs git keeps PER WORKTREE (refs/bisect, refs/rewritten,
#     refs/worktree/*) of another worktree, which git lists only from that
#     worktree (their reflogs are read). No local check can close these routes;
#     only the process prevents that: the lowering is a tracked work item under
#     review. This is a process guard that narrows what one command can do, not a
#     guarantee.
# DEFERRED: AB#1086 (R9 delete-branch-claim-overbroad, SR-8 residual, SR-15, SR-16, R13, R14)
#     What a gate.json enforces is its explicit `governance` profile when it
#     declares protected paths; the resolver's most-governed default when it
#     declares protected paths but no profile; and R0 when it declares no
#     protected path (the edit gate is then off, whatever `governance` says).
#     "Declares protected paths" means at least one non-empty string glob, as
#     the edit gate reads it; the resolver refuses a `protected` array that
#     holds anything else, and a glob with a control character in it (the edit
#     gate reads globs a line at a time and drops the empty ones, so a glob of
#     newlines is none to it). The committed versions are judged by the same
#     validators as the working ones, and one that cannot be judged — or a HEAD
#     git cannot read — is a refusal, never a zero: an uncommitted deletion or
#     lowering of either file does not lower the floor until a lowering is
#     committed. The floor follows whatever is committed at those places, by
#     whoever committed it; whether a commit was reviewed is not something this
#     script can see (R32). A rung below
#     the floor is refused (exit 3) BEFORE anything else is decided — including
#     "already recorded, unchanged" — so a record that fell behind a later
#     promotion cannot be used to re-declare the lower rung. Lowering a rung is
#     a tracked work item editing the self-protected gate.json under review
#     (docs/governance-profile.md § Demotion and promotion), never an answer to
#     an onboarding question. The floor falls only once the lowering is a commit
#     on every ref that held the higher rung; a branch that still holds it keeps
#     it, and is the one to merge or delete.
# DEFERRED: AB#1086 (R1, CR-6 skill-floor-text-stale, R7)
#   * A DEFAULT IS NOT A CHOICE, BUT IT IS WHAT IS ENFORCED. A gated gate.json
#     without a `governance` key resolves to the most-governed profile, and
#     that is the posture its edits run under today. A rung below it is refused
#     (exit 3), naming the effective default. Once a lower profile is declared
#     and committed (by the tracked work item the lowering rule requires), that
#     declaration is the floor, and the rung it declares is recorded like any
#     other.
#   * Choosing the rung already recorded changes nothing: no rewrite, no new
#     timestamp. Onboarding again never changes a rung silently.
#   * THE WORK-ITEM MARKER. Whether the record may be written is asked of the
#     edit gate itself (home/hooks/gate-tracked-edit.sh, run as a subprocess on
#     a would-be Write of the record), so its whole predicate applies with no
#     copy here: the protected-path match, fold-aware for non-ASCII names; the
#     marker read as its FIRST JSON value, an object with a non-empty string
#     `id`; the one-writer `runner` rule; and its only bootstrap — writes made
#     while no gate.json exists at all. Stricter than the edit gate, a marker
#     that is a symlink is refused, and CLAUDE_GATE_OVERRIDE is not honoured.
# DEFERRED: AB#1084 (R2, R15, SR-9, CR-5)
#     Unless the scrub below is defeated, every record written is logged to the
#     gate's evidence log (hook_log_event_checked), BEFORE the rename: the
#     entry is written and read back, and a log that cannot take it means no
#     record. The gate is run
#     with --verdict and only its explicit `VERDICT:` line is read — `allow`
#     is allowed, `deny protected-no-marker` is "no marker", and anything else
#     (a fault, no line, a line outside its vocabulary) is "could not be asked"
#     and a refusal; the gate's OWN process runs under `env -i` with an
#     allowlist (gate_env), so nothing the caller exported steers the gate.
#     This script's own shell — the one that starts the gate, reads its verdict
#     and writes the evidence — is the caller's: before its first ordinary
#     command it switches tracing off, clears the DEBUG, RETURN, ERR and CHLD
#     traps, and drops every function and alias it inherited (exported or
#     defined in BASH_ENV), and refuses — "nothing was done" — when a function
#     cannot be dropped (a readonly one). That is complete for exported
#     functions and for functions and aliases a BASH_ENV merely defines; a
#     BASH_ENV, or the caller's variables and options, can defeat it, which
#     stays inside the declared trust (like any script a runner calls), and a
#     caller who defeats it can also leave no evidence entry. The scrub, below,
#     says exactly what is and is not covered.
#     This is a PROCESS GUARD, NOT A BOUNDARY: this script
#     runs through Bash, where writing the marker is neither gated nor logged,
#     so whoever runs it can satisfy the guard. It keeps a careful agent on the
#     tracked path; review of the change is the control.
#   * A first record — none in the work tree and none committed — can lower
#     nothing that is enforced, because the floor above includes both
#     gate.json versions; what it cannot restore is a floor that only a record
#     deleted and committed away used to hold. That takes a commit on every
#     ref above; whether it was reviewed is not something this script can see.
#   * `chosen_by` is the target repository's git user.name, stripped of
#     invisible characters and trimmed. With none left the choice is refused.
#
# WHAT THIS SCRIPT TRUSTS. The record, the target's gate.json and the marker are
# UNTRUSTED input: they are tracked in a repository someone else can write to,
# and the recorded rung decides what a later onboarding may lower. So:
#   * --repo must be the repository's git toplevel, and its `.claude` must be a
#     real directory inside it — never a symlink, never a path that leaves the
#     repository, never a repository of its own (a nested `git init`, a
#     submodule, a planted .git), and committed as a directory, never
#     a gitlink — and its gate.json is never a symlink either, so the record
#     and the declaration are read and written where the edit gate looks and
#     the floor never depends on a file outside the repository's review;
#   * the record must read the way it parses (one JSON object, no duplicate key
#     — jq keeps the last occurrence while a reviewer sees the first), and it is
#     never followed through a symlink;
#   * the record is written to a temporary file in the same `.claude` directory
#     and renamed over the old one (atomic), under a lock directory that holds
#     the writer's PID: a lock whose process is gone, or one with no PID that is
#     more than a moment old, is broken by moving it aside (one rename, so one
#     waiter wins) and checking what was moved; a lock moved by mistake is
#     given back by rename(2) or removed, never moved into another lock, and
#     what a killed run left moved aside the next run removes; a lock that
#     holds anything else is refused, as is a `pid` that is a link, not a plain
#     file or too long, which is never read through; a run holds the lock only
#     while the lock that carries the name holds its PID; the lock is released
#     on HUP, INT, PIPE and TERM as well as on exit, and only when its PID is
#     read there;
#   * just before the rename, the record and gate.json must be the bytes they
#     were when the run judged them, so a record written while its lock was away
#     is not overwritten, and the run must still hold the lock. All of these are
#     checks and not holds: what changes between a check and the step it guards
#     (the rename; the removal of the lock on release; the open of `pid`) is not
#     seen (unenforced);
#     DEFERRED: AB#1082 (CR-4 header-comment-stale)
#   * every untrusted value echoed into a diagnostic is stripped of every
#     control and format character (tag characters included), the line and
#     paragraph separators, private-use characters, noncharacters and the
#     Hangul fillers — each listed by code point (JQ_DEFS below), never by a
#     Unicode property whose extent depends on the jq at hand — and bounded in
#     length by character; the record's validator rejects the same characters;
#   * the edit gate's answer is read strictly: a deny is an exit 2 with its
#     `BLOCKED:` line, and an allow is an exit 0 only once this script has
#     established what the gate needs to judge (jq, the repository's toplevel
#     as the gate will find it, a gate.json it can parse); anything else means
#     the gate could not be asked, and is a refusal.
#
# NOT DONE HERE. This script never edits gate.json: declaring the posture there
# is the onboarding step's, between `check` and `set-rung`.
#
# Usage:
#   record.sh check --repo <dir> --rung <ungated|profile>
#       Judge a choice BEFORE it is declared. Writes nothing. Prints one line;
#       refuses what set-rung would refuse (floor, chooser, marker).
#   record.sh set-rung --repo <dir> --rung <ungated|profile>
#       Record the Operator's choice, once the declaration holds it.
#   record.sh show --repo <dir>
#       Print the record and the declared posture as JSON: "status"
#       ("recorded"|"undecided"), "file", "present", when recorded "rung",
#       "chosen_by", "chosen_at", "harness_release" whenever a record exists,
#       "posture" (what the working gate.json declares and what it enforces;
#       its "profile" and "profile_source" are the resolver's — the profile its
#       dials start from, which for a repository with no protected path is
#       the most-governed default, not "ungated"; its "dials", "deviations"
#       and "warnings" are the resolver's own (a warning without invisible
#       characters): each dial's value as a gate.json `dials` override leaves
#       it, and every dial an override moved off the profile — gated or not)
#       and "consistent" (true when the recorded rung is the declared one,
#       false when not, null when undecided).
#   record.sh validate (--repo <dir> | --file <path> [--file <path> ...])
#       Validate records' shape, several in one run. Silent + exit 0 when all are
#       valid; one `onboard-record: <path> <reason>` line on stderr per refused
#       file + exit 1 otherwise (scripts/validate-config.sh calls this). With
#       --repo and no record there, the repository is undecided: that is said
#       so, and it is exit 1.
#   record.sh protects --gate-file <path>
#       Exit 0 when that gate.json protects .claude/onboarding.json, judged by
#       the edit gate itself in a scratch repository; exit 1, with the reason,
#       when it does not or cannot be judged.
#   record.sh rungs
#       Print the rung vocabulary, lowest first, one `<rung>\t<R-level>` line each.
#
# Exit: 0 ok; 1 refused (invalid record, unknown rung, no chooser, text rules
# that cannot be applied, an unreadable declaration or HEAD, a declaration that
# does not hold the rung yet, the edit gate refusing the write, a held lock);
# 2 usage; 3 refused: the choice would
# lower the rung.
# The shell this script runs in is its caller's: a function the caller exported
# (BASH_FUNC_*) or defined in BASH_ENV, or an alias, would replace a command
# this script — and the edit gate's library it sources — calls by name, among
# them the ones that start the gate, read its verdict and write the evidence
# entry. The scrub below drops them, in this order:
#   1. POSIX mode, entered by the one assignment no function can stand in for
#      (POSIXLY_CORRECT=y), finds the SPECIAL builtins before any function, so
#      `\set`, `\trap`, `\unset` and `\exit` below are the shell's own whatever
#      the caller defined. Posix mode is checked (SHELLOPTS) before it is relied
#      on; when it was not entered, the shell ends there with nothing done, by
#      an expansion (${var:?}) rather than a command (readonly variables of the
#      caller's can defeat that check, below).
#   2. Tracing and the traps that run between commands are switched off FIRST
#      (`\set +xv`; DEBUG, RETURN, ERR and CHLD cleared), so that no trace and
#      no trap runs between the commands that follow. A DEBUG trap runs before the command
#      that clears it, so it can still define a function there; step 3 drops
#      what it defined.
#   3. The one function name the rest of the scrub needs is dropped:
#      `builtin`. A `builtin` that cannot be dropped (readonly) ends the shell
#      — a refusal, nothing done. Posix mode is then left again (it is not the
#      mode this script is written for; `unset POSIXLY_CORRECT` leaves it on
#      /bin/bash 3.2.57 and bash 5.3 alike, and the tests run on both).
#      Aliases are live in posix mode, so each command word from `\unset` to
#      the aliases' removal is backslash-escaped (an alias is never expanded
#      for it); only the `case` word before them could still be one, and an
#      alias on it is the caller's own code running before the scrub (below).
#   4. Every command from here on that could be a function — read, unset,
#      declare, unalias — is called as `builtin <name>`, aliases are removed
#      (and leaving posix mode turns their expansion off again), and every
#      function still defined is unset, one by one. Nothing runs after a
#      failed `unset -f` (no `|| true`, which a readonly `true` would answer):
#      a function that cannot be dropped is never called, only found by 5.
#   5. What is left is CHECKED, not assumed: a function that survived (a
#      `readonly -f` one, which `unset -f` cannot remove) is a refusal, with
#      nothing done and nothing written.
#   6. So is every READONLY VARIABLE the caller's BASH_ENV left behind: bash
#      itself marks only a few readonly (BASH_VERSINFO, EUID, PPID, SHELLOPTS,
#      UID, and BASHOPTS from bash 4.1), and any other is a refusal, with
#      nothing done and nothing written. Why a refusal and not a fix: a
#      function's `local x=...` on a variable the caller made readonly fails
#      silently, and the function carries on with the CALLER'S value of x (the
#      names this script's functions use, `home` and `keep` among them), a
#      readonly `keep` hangs bash 3.2, and a readonly GATE_ENV_KEEP, RESOLVER
#      or FEEDBACK_DIR ends the script early with status 0 and no output on
#      bash 3.2. No variable of this script's is safe to assign to once the
#      caller has marked it, so the check comes before the first one is set.
#      Relied on for the list: `declare -r` in a fresh shell of the bash 3.2.57
#      and 5.3.15 this was run with (3.2.57: the five without BASHOPTS), the
#      5.3 manual, which calls exactly these six "read-only" (BASH_ARGV0,
#      BASHPID, GROUPS and the rest are not), and the 5.3 CHANGES file, which
#      adds or removes none between 5.2 and 5.3 — so the bash 5.2 of
#      ubuntu-24.04, which could not be run, is taken to mark the same six. Not
#      read: bash's source. Not covered: another attribute the caller gives a
#      name this script uses (a nameref, say) — that is a caller who controls
#      this shell, which the next paragraph says this scrub is not a boundary for.
#   7. The caller's options that change what a glob or a pattern matches
#      (failglob, nullglob, noglob, dotglob, nocaseglob, nocasematch, extglob),
#      noclobber, and the variable GLOBIGNORE are reset, the options before step
#      6 runs and the variable after it (a readonly one is step 6's refusal):
#      with failglob on, a glob that matched nothing ended the script, on bash
#      3.2 with status 0 and nothing recorded. NOT covered: an exported
#      SHELLOPTS of noexec (no command runs) or onecmd (the shell stops after
#      the first) ends the run with status 0 and nothing done (unenforced).
# What this holds, and what it does not. It is complete for functions the
# caller exported (BASH_FUNC_*) and for functions and aliases a BASH_ENV merely
# defines — a DEBUG trap that defines one, too, up to the command that clears
# it: none of them is run, and a readonly one makes this script refuse. It is
# NOT a boundary against a caller who controls this shell's startup, variables
# or options: a BASH_ENV, or the caller's shell variables and options, can
# defeat it. The means shown are `enable -n unset` (a disabled special
# builtin, so a function stands in for `\unset`); `shopt -s extdebug` turned on
# from a DEBUG trap that then returns non-zero, which skips the scrub's own
# commands; `readonly POSIXLY_CORRECT` with `readonly _scrub_ok`, which lets
# the posix check pass without posix mode; and an exported SHELLOPTS=xtrace
# with a PS4 that runs commands (bash 5.3's `${ cmd; }` runs in this shell),
# which run until `\set +xv` has switched tracing off. A signal trap other than
# the CHLD one cleared above is not stopped either (not shown: a signal the
# caller delivers runs it). What a BASH_ENV, an alias, a trap or a PS4 ran
# before the commands that clear them is the caller's own code running before
# the scrub. That stays inside the declared trust — a caller who controls this
# shell controls this script (gate_env bounds only the gate's own process) —
# and a caller who defeats the scrub can also leave no evidence entry. The
# posix round trip leaves two things as they are, and neither is claimed away:
# bash 5 leaves inherit_errexit on after it, and a caller's POSIXLY_CORRECT is
# not passed on to the children.
# DEFERRED: AB#1084 (R10, R11, R12, R16, R17)
POSIXLY_CORRECT=y
case ":${SHELLOPTS-}:" in *:posix:*) _scrub_ok=1;; *) _scrub_ok=;; esac
_scrub_ok=${_scrub_ok:?record.sh: could not enter the shell mode its scrub needs — nothing was done}
\set +xv
\trap - DEBUG RETURN ERR CHLD
\unset -f builtin || \exit 1
\builtin unalias -a 2>/dev/null
builtin unset POSIXLY_CORRECT
while IFS= builtin read -r _inherited_fn; do
  builtin unset -f -- "${_inherited_fn#declare -f* }" 2>/dev/null
done < <(builtin declare -F)
builtin unset _inherited_fn _scrub_ok
case "$(builtin declare -F)" in
  "") ;;
  *) builtin echo "record.sh: a shell function inherited from the caller could not be dropped — nothing was done" >&2
     builtin exit 1;;
esac

# Step 7 of the scrub (header), its options half: set before step 6, so that
# step 6's own patterns match exactly.
\set +f +C
builtin shopt -u failglob nullglob dotglob nocaseglob nocasematch extglob

# Step 6 of the scrub (header): a readonly variable bash did not make readonly
# itself is a refusal. It runs in a subshell, so its own variables are gone
# afterwards, and it assigns to none that it has not first unset (a readonly one
# cannot be: that is a refusal too). Nothing it decides is read back from a
# variable the caller could have pre-set, no function is called (all dropped
# above, and `builtin` is the shell's own), and `declare -r` is run by the
# builtin, so a caller's `declare` function cannot fake the listing. A listing
# that cannot be read (a readonly IFS, say, makes `read` fail) is a refusal, not
# a pass: the sentinel is BASH_VERSINFO, which every bash lists. The listing is
# in `declare -r` form, or `readonly` form while posix mode is still on; a
# continuation line of a multi-line value can add a name to the refusal, never
# take one away. Names are shown only if they are plain identifiers.
if ! (
  builtin unset -v _ro_line _ro_name _ro_ok _ro_seen _ro_bad _ro_n 2>/dev/null || {
    builtin echo "record.sh: a shell variable the caller made readonly (one of the _ro_ variables of this check) is not one bash makes readonly itself — nothing was done" >&2
    builtin exit 1
  }
  _ro_ok=" BASH_VERSINFO EUID PPID SHELLOPTS UID "
  case "${BASH_VERSINFO[0]}.${BASH_VERSINFO[1]}" in
    [0-3].*|4.0) ;;
    *) _ro_ok="${_ro_ok}BASHOPTS " ;;
  esac
  _ro_seen=; _ro_bad=; _ro_n=0
  while IFS= builtin read -r _ro_line; do
    case $_ro_line in
      "declare -"*" "*) _ro_name=${_ro_line#declare -* } ;;
      "readonly -"*" "*) _ro_name=${_ro_line#readonly -* } ;;
      "readonly "*) _ro_name=${_ro_line#readonly } ;;
      *) continue ;;
    esac
    _ro_name=${_ro_name%%=*}
    case $_ro_name in
      BASH_VERSINFO) _ro_seen=1 ;;
    esac
    case $_ro_name in
      "") _ro_name="?" ;;
      *[!A-Za-z0-9_]*) _ro_name="?" ;;
      *) case $_ro_ok in *" $_ro_name "*) continue ;; esac ;;
    esac
    _ro_n=$((_ro_n + 1))
    if [ "$_ro_n" -le 8 ]; then _ro_bad="${_ro_bad:+$_ro_bad, }$_ro_name"; fi
  done < <(builtin declare -r)
  case $_ro_seen in
    1) ;;
    *) builtin echo "record.sh: the list of readonly variables could not be read — nothing was done" >&2
       builtin exit 1 ;;
  esac
  case $_ro_n in
    0) ;;
    *) builtin echo "record.sh: a shell variable the caller made readonly (${_ro_bad}) is not one bash makes readonly itself — a function's local of that name would silently keep the caller's value — nothing was done" >&2
       builtin exit 1 ;;
  esac
); then
  builtin exit 1
fi
builtin unset GLOBIGNORE  # step 7's other half

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd -P)"
HARNESS_ROOT="$(cd "$SCRIPT_DIR/../.." && pwd -P)"
# Every jq here runs without the caller's ~/.jq (AB#1054), as the edit gate's
# own do: the neutral jq of home/hooks/jq-neutral.sh. _rec_jq (below) keeps its
# own fixed HOME and working directory, which the text rules' include needs.
# shellcheck source=/dev/null
[ ! -f "$HARNESS_ROOT/home/hooks/jq-neutral.sh" ] \
  || . "$HARNESS_ROOT/home/hooks/jq-neutral.sh"
RESOLVER="$HARNESS_ROOT/scripts/governance-profile.sh"
HOOK_LIB="$HARNESS_ROOT/home/hooks/lib.sh"
EDIT_GATE="$HARNESS_ROOT/home/hooks/gate-tracked-edit.sh"
RECORD_SCHEMA="onboarding/v1"
RECORD_REL=".claude/onboarding.json"
UNGATED="ungated"
TAB="$(printf '\t')"

# Characters never let through into a diagnostic or a recorded name. There is
# ONE list of them, and it is not kept here: scripts/feedback/text.jq (the
# feedback port's text rules) defines fb_invisible_cp, fb_space_cp and
# fb_forbidden_cp on CODE POINTS, one commented range per line, complete for
# Unicode 16 (every Default_Ignorable_Code_Point, every Cf, Co and
# noncharacter), and tests/harness/feedback-port.bats checks every code point
# against a fixed range list. This script includes that module and copies
# nothing from it, so a code point added there is refused here too, and a
# reviewer reads one list. The list is by code point, never by a Unicode
# property (\p{...}), so whether a record is valid does not depend on the
# Unicode version of the jq at hand.
#   * a diagnostic (`clean`/`san`): each space-like code point (fb_space_cp:
#     TAB, C1 controls, NBSP and the other space separators, U+2028/2029, the
#     blank symbols) becomes one space, every other forbidden one
#     (fb_removed_cp: controls, format characters, variation selectors, tags,
#     private use, noncharacters, the fillers) is dropped, and so is LF, which
#     the feedback text keeps and a one-line diagnostic cannot; then the cut by
#     character.
#   * the recorded name (`chooser`): the same, except that the C1 controls
#     (U+0080-009F) and the two blank symbols (U+2800, U+1D159) are DROPPED
#     rather than made a space — they render as nothing, so
#     "Ola<U+2800>Operator" is "OlaOperator", not two words. Every U+FE0E and
#     U+FE0F is dropped too (they are in the module's invisible set), so a name
#     recorded now never carries a presentation selector: "<heart><U+FE0F>" is
#     recorded as "<heart>", and "Ola" and "Ola<U+FE0F>" cannot be two names
#     that read alike. Then trimmed. It is empty when nothing but U+0020 is left.
#   * the validator (`rec_plain`): a code point of fb_forbidden_cp, or LF,
#     anywhere refuses the name — with one exception: U+FE0E or U+FE0F directly
#     after a code point that is neither forbidden nor a space is accepted, so
#     a record already holding an emoji with its presentation selector stays
#     valid (the chooser no longer writes one). A selector at the start, two in
#     a row, or after anything else is refused. A name of U+0020 only is
#     refused too. A refused name is named by code point and position, and a
#     record only an older writer could have written is told so (see
#     REFUSED_MARK).
# Unassigned code points are NOT refused (that set shrinks with every Unicode
# version: a newer emoji would be valid on one machine and refused on another).
#
# The module is included the way the feedback port includes it (lib.sh _fb_jq):
# jq runs from the module's own directory with `include "text" {search: "./"}`,
# because jq 1.6 searches the working directory before any -L path, so a text.jq
# in the caller's directory could otherwise stand in for it (see _rec_jq).
FEEDBACK_DIR="$HARNESS_ROOT/scripts/feedback"
# DEFERRED: AB#1082 (R4 local-code-point-literals)
# shellcheck disable=SC2016  # $c and $i are jq variables, not shell expansions
JQ_DEFS='include "text" {search: "./"};
def rec_gone: . == 10 or fb_removed_cp;
def rec_blank_symbol: . == 10240 or . == 119129;
def rec_c1: . >= 128 and . <= 159;
def rec_forbidden: . == 10 or fb_forbidden_cp;
def rec_clean: explode | map(if rec_gone then empty elif fb_space_cp then 32 else . end) | implode;
# What a diagnostic or a recorded name can show is bounded, and so is the work
# done for it: no per-character filter runs over more than rec_scan times what
# can be shown, whatever the length of the untrusted value (the whole value is
# only measured and sliced, which jq does in C, in one pass).
def rec_scan: 32;
def rec_name_max: 128;
def rec_clean_max($max):
  (.[:$max * rec_scan]) as $head
  | ($head | rec_clean) as $c
  | if ($c | length) > $max then $c[:$max] + "..."
    elif ($head | length) < length then $c + "..."
    else $c end;
def rec_selector: . == 65038 or . == 65039;
def rec_shapes: . != 32 and (rec_forbidden | not);
# DEFERRED: AB#1082 (R10, chooser-bound-truncates-name-silently)
def rec_chooser:
  reduce (.[:rec_name_max * rec_scan] | explode)[] as $c ([];
    if ($c | rec_gone or rec_blank_symbol or rec_c1) then .
    elif ($c | fb_space_cp) then . + [32]
    else . + [$c] end)
  | fb_trim_cps([32]) | .[:rec_name_max] | fb_trim_cps([32])
  | if length == 0 then "" else implode end;
def rec_refused($c; $i):
  ($c[$i] | rec_forbidden)
  and ((($c[$i] | rec_selector) and $i > 0 and ($c[$i - 1] | rec_shapes)) | not);
def rec_plain:
  type == "string" and length > 0 and length <= rec_name_max
  and (explode as $c
       | ($c | any(.[]; . != 32))
         and all(range(0; $c | length); rec_refused($c; .) | not));
# The first refused character, looked for in the first rec_name_max + 1
# characters only: a name longer than rec_name_max is refused for its length
# whatever follows, and whether character i is refused depends on character
# i - 1 alone, so a prefix gives the same answer for the positions it holds.
def rec_first_refused:
  (.[:rec_name_max + 1] | explode) as $c
  | first(range(0; $c | length) | select(rec_refused($c; .))) // null;
def rec_hex:
  if . < 16 then "0123456789ABCDEF"[.:. + 1]
  else ((. / 16 | floor) | rec_hex) + "0123456789ABCDEF"[(. % 16):(. % 16) + 1] end;
def rec_cp: "U+" + (rec_hex | if length < 4 then ("0" * (4 - length)) + . else . end);'

# JQ_PROBE — what the startup check runs: every entry point of JQ_DEFS, once. (jq
# drops a definition nothing refers to before it binds names, so a module that
# lacks what a definition needs is only found out by calling the definition.)
JQ_PROBE='("a" | rec_clean, rec_clean_max(8), rec_chooser, rec_plain, rec_first_refused), (65 | rec_cp)'

# _rec_jq <jq args> — jq with the shared text rules in scope, run from the
# module's own directory and with HOME there too (it holds no .jq), as the
# feedback port's _fb_jq does. File arguments must be absolute paths. Every
# failure is status 1, never jq's own: 3 is jq's "compile error" and this
# script's "the choice would lower the rung", and a fault of the text rules must
# never read as that.
_rec_jq() {
  (
    cd "$FEEDBACK_DIR" 2>/dev/null || exit 1
    HOME="$FEEDBACK_DIR" exec jq "$@"
  ) || return 1
}

say() { printf 'onboard-record: %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177')" >&2; }
refuse() { say "$1"; exit 1; }
usage_error() { say "$1"; exit 2; }

{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || refuse "jq is not on PATH — the record cannot be read or written"
[ -f "$FEEDBACK_DIR/text.jq" ] || refuse "the harness's text rules ($FEEDBACK_DIR/text.jq) are missing — nothing can be cleaned or judged"

# What a fault of the text rules is called, wherever it is met: a refusal (exit
# 1) that names the module — never a blame of the record, of git's user.name or
# of a path, and never exit 3.
TEXT_RULES_FAULT="the harness's text rules ($FEEDBACK_DIR/text.jq) cannot be applied — nothing can be cleaned or judged, so nothing was recorded"
# The module is there, but is it usable? Compile the definitions once, before
# anything is judged: a text.jq that cannot be read or does not compile refuses
# here, at once, whatever the subcommand. (A fault that appears after this
# point is handled where it is met: clean, chooser, record_verdict.)
if ! rules_err="$(_rec_jq -n "$JQ_DEFS $JQ_PROBE" 2>&1 >/dev/null)"; then
  refuse "$TEXT_RULES_FAULT: ${rules_err%%$'\n'*}"
fi

# ---------------------------------------------------------------------------
# Cleanup, for every subcommand: the scratch directory, the temporary record,
# the lock. Signals are turned into exits so the EXIT trap runs for them too —
# a run killed by SIGPIPE (`record.sh ... | head -1`) must not leave its lock.
# ---------------------------------------------------------------------------
created_claude=0; locked=0; tmp=""; lock=""; scratch=""; claude=""; aside=""; aside_stale=0
cleanup() {
  [ -z "$tmp" ] || rm -f "$tmp"
  # Only a lock that still holds this process's PID is this process's to
  # remove: one moved aside and replaced meanwhile belongs to another run. A
  # check and then a removal by name: a replacement that lands between the two
  # is removed (unenforced).
  if [ "$locked" -eq 1 ] && lock_kept; then
    rm -f "$lock/pid" 2>/dev/null || true
    rmdir "$lock" 2>/dev/null || true
  fi
  [ "$created_claude" -eq 0 ] || rmdir "$claude" 2>/dev/null || true
  [ -z "$scratch" ] || rm -rf "$scratch"
}
# A signal trap cleans up itself rather than relying on `exit` to run the EXIT
# trap: bash 5 does not run the EXIT trap for an `exit` made from a SIGPIPE
# trap (bash 3.2 does), and that is exactly the `| head -1` case.
on_signal() { trap - EXIT; [ -z "$aside" ] || settle_aside; cleanup; exit "$1"; }
trap cleanup EXIT
trap 'on_signal 129' HUP
trap 'on_signal 130' INT
trap 'on_signal 141' PIPE
trap 'on_signal 143' TERM

# clean <string> [max] — the string with every unsafe character removed; when
# max > 0, bounded to max CHARACTERS (never a cut through a multi-byte one),
# a cut marked so it cannot pass for the whole; the work done is bounded with it
# (rec_clean_max looks at no more than max * rec_scan characters of the value).
# Paths this script was given are cleaned unbounded (they are the caller's own
# argument, not a value read from a record), so a command it suggests stays
# runnable.
# DEFERRED: AB#1082 (CR-2 path-clean-changes-visible-characters)
# Should the text rules fail after the startup check, nothing of the value is
# shown (a marker is) — never a blank, never the value unfiltered.
clean() {
  # shellcheck disable=SC2016  # $max is a jq variable, not a shell expansion
  printf '%s' "$1" | _rec_jq -Rrs --argjson max "${2:-0}" "$JQ_DEFS"'
    if $max > 0 then rec_clean_max($max) else rec_clean end' \
    || printf '%s' "<text rules unavailable>"
}
# san <string> — an UNTRUSTED value made safe for a diagnostic.
san() { clean "$1" 80; }

# _git_clean — git against exactly one repository, reading what the repository
# holds and nothing the caller can steer. Two things are removed or switched off:
#   * the variables that would point git at another repository, work tree, index
#     or object store (GIT_REPO_VARS), so an inherited GIT_DIR cannot make the
#     record name another repo's release or another repo's user; and EVERY OTHER
#     GIT_* variable the caller exported but the few kept (below), because each
#     is a way to change what git reads or reports: GIT_REF_PARANOIA (git stops
#     refusing a ref it cannot read), GIT_REPLACE_REF_BASE, GIT_SHALLOW_FILE,
#     GIT_QUARANTINE_PATH (an extra object directory), the GIT_*_PATHSPECS
#     switches, GIT_TRACE* (words on stderr, which the ref reads take for a
#     refusal) (SR-11);
#   * the DERIVED data git trusts on read and does not verify (SR-10): the
#     commit-graph (a forged parent link makes a commit a ref was moved off look
#     like an ancestor of what the ref names now), the multi-pack-index, pack
#     bitmaps and reverse indexes. Each is a cache of what the packs and loose
#     objects hold, and `-c` switches it off above the environment's and the
#     repository's own configuration. What is left is the object store itself (a
#     pack, its .idx, a loose object), which is the "forges objects" residual.
# Kept: the configuration given through the environment (GIT_CONFIG_*) and
# GIT_EXEC_PATH — a sandbox may depend on them, which is one more reason
# chosen_by is a label; the `-c` settings below sit above them.
# The repository variables are ONE list (GIT_REPO_VARS); gate_env's allowlist
# leaves out every GIT_* variable, these included, so what the two let git see
# cannot drift.
GIT_REPO_VARS=(GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR GIT_INDEX_FILE
               GIT_OBJECT_DIRECTORY GIT_ALTERNATE_OBJECT_DIRECTORIES GIT_NAMESPACE)
GIT_KEEP_RE='^(GIT_CONFIG_(COUNT|KEY_[0-9]+|VALUE_[0-9]+|PARAMETERS|GLOBAL|SYSTEM|NOSYSTEM)|GIT_EXEC_PATH)$'
_git_clean() {
  local -a unset_args=()
  local v
  for v in "${GIT_REPO_VARS[@]}"; do unset_args+=(-u "$v"); done
  while IFS= read -r v; do
    [[ "$v" =~ $GIT_KEEP_RE ]] || unset_args+=(-u "$v")
  done < <(compgen -e GIT_ || true)
  # GIT_NO_REPLACE_OBJECTS: a replace ref (refs/replace/*) swaps one object for
  # another wherever git reads it, so a tree or commit this script judges could
  # be a different one from the history the repository holds. Every read here
  # is of the objects the repository stores under their own ids, not their
  # replacements. The setting is also passed as `-c core.useReplaceRefs=false`:
  # on a git older than 2.43 a repository's own core.useReplaceRefs=true can
  # turn replace refs back on over the environment variable (SR-5). That is the
  # whole of it — git does not re-hash an object it reads, so an object store
  # whose files were rewritten in place is read as it stands (SR-3).
  env "${unset_args[@]}" GIT_NO_REPLACE_OBJECTS=1 git -c core.useReplaceRefs=false \
      -c core.commitGraph=false -c core.multiPackIndex=false \
      -c pack.useBitmaps=false -c pack.readReverseIndex=false "$@"
}

# harness_release — the release of the harness this script ships in; `unknown`
# when it cannot be read or is not well-formed (the same rules the feedback
# port applies to the version it reports: scripts/feedback/lib.sh). A root with
# a .git entry of its own (a clone's directory, a worktree's file) is asked with
# git, and --git-dir names that entry, so git never searches the directories
# above. A root without one is a release exported by scripts/install.sh: git,
# which could only answer for an enclosing repository, is not asked (SR-31), and
# the tag is read from the release's own manifest (RELEASE_MANIFEST and
# RELEASE_SCHEMA in install.sh hold the same two literals). A manifest that is
# missing, unreadable, a link or malformed gives `unknown`.
harness_release() {
  local v="" m="$HARNESS_ROOT/.release.json" re='^[A-Za-z0-9][A-Za-z0-9._+-]{0,63}$'
  if [ -e "$HARNESS_ROOT/.git" ] || [ -L "$HARNESS_ROOT/.git" ]; then
    v="$(_git_clean -C "$HARNESS_ROOT" --git-dir="$HARNESS_ROOT/.git" describe --tags --always 2>/dev/null)" || v=""
  elif [ ! -L "$m" ] && [ -f "$m" ] && [ -r "$m" ]; then
    # shellcheck disable=SC2016  # $schema is a jq variable, not a shell expansion
    v="$(jq -r --arg schema 'harness-release/v1' '
      if .schema == $schema
         and (.tag | type == "string" and test("\\A[A-Za-z0-9._+-]+\\z"))
         and (.commit | type == "string" and test("\\A([0-9a-f]{40}|[0-9a-f]{64})\\z"))
      then .tag else error("malformed manifest") end' "$m" 2>/dev/null)" || v=""
  fi
  [[ "$v" =~ $re ]] || v="unknown"
  printf '%s' "$v"
}

# need_hook_lib — the edit gate's helper library, sourced here, for its
# evidence log: a record is written only once its entry is in it. Always
# sourced, never taken as already loaded: a hook_log_event_checked that was
# already defined is not the gate's own. A missing or broken library is a
# refusal — without it the record has no evidence, and the edit gate itself
# cannot judge anything.
need_hook_lib() {
  [ -f "$HOOK_LIB" ] || refuse "the edit gate's library ($(clean "$HOOK_LIB")) is missing — nothing can be judged as the edit gate judges it"
  # shellcheck source=/dev/null
  . "$HOOK_LIB" || refuse "the edit gate's library ($(clean "$HOOK_LIB")) cannot be loaded"
  declare -F hook_log_event_checked >/dev/null 2>&1 \
    || refuse "the edit gate's library ($(clean "$HOOK_LIB")) has no hook_log_event_checked"
}

# scratch_dir — a private scratch directory (created on first use, removed on
# exit) for the committed versions read out of HEAD and for the scratch
# repositories the edit gate is asked about. Never inside the target.
scratch_dir() {
  if [ -z "$scratch" ]; then
    scratch="$(mktemp -d "${TMPDIR:-/tmp}/onboard-record.XXXXXX" 2>/dev/null)" \
      || { scratch=""; refuse "cannot create a scratch directory in ${TMPDIR:-/tmp} — nothing was judged"; }
    scratch="$(cd "$scratch" && pwd -P)"
  fi
}

# run_resolver <args...> — run the governance resolver, a bash child of this
# script, in the edit gate's environment (gate_env: `env -i` plus an allowlist,
# below) with HOME at the harness's own scripts/feedback directory (which holds
# no .jq: _rec_jq relies on the same). The scrub above only cleans THIS shell,
# and a child bash runs the file BASH_ENV names before its first line, so the
# variable is removed outside the shell, where nothing the caller's startup code
# does to it (`readonly BASH_ENV` included, on bash 3.2) can keep it. A CHLD
# trap the caller's BASH_ENV sets would fire in the resolver whenever one of its
# children exits, and on Linux (bash 5.2) the trap's text is then sometimes
# parsed in the middle of the resolver's command substitution — "unexpected EOF
# while looking for matching `)'", exit 2 — so record.sh refused, about half the
# time, with "the governance resolver failed" (AB#1087).
# What the caller cannot steer: BASH_ENV, ENV, SHELLOPTS, BASHOPTS, BASH_FUNC_*,
# GIT_*, HOME (jq 1.6 loads $HOME/.jq into every program, and a definition there
# overrides a builtin) — HOME included only because of the readonly-variable
# check at the top of this script (step 6 of the scrub): without it a caller's
# BASH_ENV could `readonly home=<dir with a .jq>`, gate_env's `local home="$1"`
# would then fail silently and hand the resolver that directory (AB#1087, S5).
# What it still can: PATH (the resolver finds bash, jq, tr,
# cut and head by it, as the rest of this script does), TMPDIR, the locale, and
# who is acting (GATE_ENV_KEEP).
# DEFERRED: AB#1088 — the same class stays open in the four other scripts that
# start the resolver (validate-config.sh, install.sh, governance-promotion.sh,
# verify-requirement-adoption.sh), in the edit gate's own HOME (the caller's, see
# AB#1084) and in `bash` itself, which is found by PATH rather than being
# "$BASH".
run_resolver() {
  gate_env "$FEEDBACK_DIR" bash "$RESOLVER" "$@"
}

# load_vocabulary — set VOCAB to `<rung>\t<level>` lines, LOWEST first:
# `ungated` (0), then every profile the resolver knows, by its R-level, and
# LEVELS_JSON to the same as {"<rung>": level}. Read from the resolver; a
# resolver that answers nothing, or answers something malformed, is a refusal,
# never an empty vocabulary that would let any rung — or none — through. Called
# ONCE, in the main shell (never inside a $(...), where both the refusal and the
# cached value would be lost), before anything reads the vocabulary.
VOCAB=""
LEVELS_JSON=""
load_vocabulary() {
  local out rows
  [ -f "$RESOLVER" ] || refuse "the governance resolver is missing ($(clean "$RESOLVER")) — the rung vocabulary cannot be read"
  # Only the vocabulary is wanted, so resolve a gate file that cannot exist:
  # nothing can be created below /dev/null, so no repository is read and no
  # temporary file is needed.
  if ! out="$(run_resolver --with-vocabulary --gate-file /dev/null/absent-gate.json 2>/dev/null)"; then
    refuse "the governance resolver failed — the rung vocabulary cannot be read"
  fi
  # Every profile must be well-formed; one that is not makes the whole answer
  # unusable rather than silently shrinking the vocabulary.
  if ! rows="$(printf '%s' "$out" | jq -r '
        .vocabulary.profiles
        | if type == "array" and length > 0
             and all(.[]; (.name | type == "string") and (.name | test("\\A[a-z][a-z0-9-]{0,31}\\z"))
                          and (.rung | type == "string") and (.rung | test("\\AR[1-9]\\z")))
          then .[] | "\(.name)\t\(.rung | ltrimstr("R"))"
          else error("malformed vocabulary") end' 2>/dev/null)" || [ -z "$rows" ]; then
    refuse "the governance resolver returned no usable profile vocabulary"
  fi
  if printf '%s\n' "$rows" | cut -f1 | grep -qx "$UNGATED"; then
    refuse "the governance resolver names a profile '$UNGATED', which collides with rung R0"
  fi
  VOCAB="$(printf '%s\t0\n%s\n' "$UNGATED" "$rows" | sort -t "$TAB" -k2,2n)"
  LEVELS_JSON="$(printf '%s\n' "$VOCAB" | jq -R -s -c '
    split("\n") | map(select(length > 0) | split("\t") | {(.[0]): (.[1] | tonumber)}) | add')"
}

rung_vocabulary() { printf '%s\n' "$VOCAB"; }

# rung_level <rung> — the rung's level; returns 1 when it is not in the vocabulary.
rung_level() {
  # A plain loop over the lines rather than a here-document or here-string:
  # bash 3.2 backs both with a temp file, which a sandboxed run may not create.
  # The lines hold only names and digits the loader validated, so the unquoted
  # split cannot glob.
  local line IFS='
'
  for line in $VOCAB; do
    if [ "${line%%"$TAB"*}" = "$1" ]; then printf '%s' "${line#*"$TAB"}"; return 0; fi
  done
  return 1
}

rung_list_text() {
  rung_vocabulary | cut -f1 | tr '\n' ' ' | sed 's/ $//; s/ /, /g'
}

# REFUSED_MARK — the phrase that ends the reason given for a chosen_by that holds
# a character the harness's text rules refuse (see record_problems). It is TEXT
# only: nothing is ever chosen by searching a reason for it, because a reason can
# embed text taken from the record (the repeated-key reason does, sanitised, but
# a record can still spell the phrase). That case is told structurally:
# record_problems returns 4 for it, and record_verdict sets WHY_REFUSED_CHAR.
REFUSED_MARK="the harness's text rules refuse in a name"

# record_problems <file> — the SINGLE predicate for "is this a well-formed
# onboarding/v1 record". Prints one reason and returns 1 when it is not, 4 when
# it is not because chosen_by holds a character the text rules refuse (the same
# reason, told apart by the status the jq program itself raised, never by
# reading the reason), or 2 when the text rules themselves cannot be applied (the
# reason is then TEXT_RULES_FAULT); silent, return 0 when it is. Every jq pattern is anchored
# with \A...\z: jq's `$` also matches before a final newline, so "…Z\n" would
# otherwise pass. Call it through record_verdict.
record_problems() {
  local f="$1" n dup why out
  if [ -L "$f" ]; then printf '%s' "is a symlink — a record is never read through one"; return 1; fi
  if [ ! -f "$f" ]; then printf '%s' "is not a regular file"; return 1; fi
  if [ ! -r "$f" ]; then printf '%s' "is not readable"; return 1; fi
  if ! n="$(jq -s 'length' "$f" 2>/dev/null)"; then printf '%s' "is not valid JSON"; return 1; fi
  if [ "$n" -ne 1 ]; then printf '%s' "holds $n top-level JSON values, not exactly one"; return 1; fi
  if ! jq -e 'type == "object"' "$f" >/dev/null 2>&1; then printf '%s' "is not a JSON object"; return 1; fi
  # Duplicate keys at the top level and inside `governance`, counted per key
  # occurrence over jq's event stream (which, unlike the parsed object, still
  # holds both) — the same technique, and the same reason, as the resolver's.
  if ! dup="$(jq -rn --stream '
        def occ($depth): select((length == 2 and (.[0]|length) == $depth)
                             or (length == 1 and (.[0]|length) == $depth + 1));
        reduce (inputs | (occ(1) | ["top", .[0][0]]),
                         (occ(2) | select(.[0][0] == "governance") | ["gov", .[0][1]])) as $k
          ({}; .[$k[0]][$k[1] | tostring] += 1)
        | [ (.top // {} | to_entries | map(select(.value > 1) | .key)),
            (.gov // {} | to_entries | map(select(.value > 1) | "governance." + .key)) ]
        | add | join(", ")' "$f" 2>/dev/null)"; then
    printf '%s' "could not be scanned for duplicate keys"; return 1
  fi
  if [ -n "$dup" ]; then printf '%s' "repeats key(s) [$(san "$dup")] — the last occurrence would silently win"; return 1; fi
  # The record is read on stdin: _rec_jq runs from another directory, and a
  # relative --file path would not be found from there.
  # DEFERRED: AB#1082 (CR-3 redirect-order-raw-path)
  # shellcheck disable=SC2016  # $schema and $levels are jq variables, not shell expansions
  out="$(_rec_jq -r --arg schema "$RECORD_SCHEMA" --arg mark "$REFUSED_MARK" --argjson levels "$LEVELS_JSON" "$JQ_DEFS"'
      # A real UTC calendar time: the shape, then every field in its range
      # (a 9999-99-99T99:99:99Z or a February 30th is not a time anybody chose).
      def iso:
        if type == "string" and test("\\A[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z\\z") then
          [.[0:4], .[5:7], .[8:10], .[11:13], .[14:16], .[17:19]] | map(tonumber) as [$y, $mo, $d, $h, $mi, $s]
          | $y >= 1970 and $mo >= 1 and $mo <= 12 and $d >= 1
            and $d <= ([31, (if ($y % 4 == 0 and $y % 100 != 0) or $y % 400 == 0 then 29 else 28 end),
                        31, 30, 31, 30, 31, 31, 30, 31, 30, 31][$mo - 1])
            and $h <= 23 and $mi <= 59 and $s <= 59
        else false end;
      def plain: rec_plain;
      def rung_ok: type == "string" and (. as $r | $levels | has($r));
      if (keys - ["schema", "harness_release", "governance", "legacy"]) | length > 0 then
        "carries a key other than schema, harness_release, governance and legacy"
      elif .schema != $schema then "does not declare schema \($schema)"
      elif (.harness_release | type == "string" and test("\\A[A-Za-z0-9][A-Za-z0-9._+-]{0,63}\\z")) | not then
        "has no well-formed harness_release"
      elif (.legacy | type) != "array" then "has no legacy array"
      elif has("governance") | not then ""
      elif (.governance | type) != "object" then "has a governance value that is not an object"
      elif (.governance | keys) != ["chosen_at", "chosen_by", "rung"] then
        "has a governance object without exactly rung, chosen_by and chosen_at"
      elif (.governance.rung | rung_ok) | not then
        "names a governance.rung that is not in the vocabulary (\($levels | to_entries | sort_by(.value) | map(.key) | join(", ")))"
      elif (.governance.chosen_by | plain) | not then
        "has a governance.chosen_by that is not a plain, non-blank name of at most 128 characters" as $base
        # A name a character of which the rules refuse is told by code point and
        # position: an older writer kept some (NBSP, U+3000, U+2800, U+034F, a
        # doubled selector), and that record is then repaired, not guessed at.
        # This branch alone answers an array: [true, reason], the status the
        # caller acts on; every other reason is a string.
        | (.governance.chosen_by | if type == "string" then rec_first_refused else null end) as $i
        | if $i == null then $base
          else [true, $base + " (character \($i + 1) is \(.governance.chosen_by | .[$i:$i + 1] | explode[0] | rec_cp), which \($mark))"] end
      elif (.governance.chosen_at | iso) | not then
        "has a governance.chosen_at that is not a real UTC YYYY-MM-DDThh:mm:ssZ time"
      else "" end
      | if type == "array" then "1" + .[1] else "0" + . end' <"$f" 2>/dev/null)" || {
    # Not the record's fault when the text rules themselves are what fails now.
    if _rec_jq -n "$JQ_DEFS $JQ_PROBE" >/dev/null 2>&1; then printf '%s' "could not be judged"; return 1; fi
    printf '%s' "$TEXT_RULES_FAULT"; return 2
  }
  why="${out:1}"
  if [ "${out:0:1}" = 1 ]; then printf '%s' "$why"; return 4; fi
  if [ -n "$why" ]; then printf '%s' "$why"; return 1; fi
  return 0
}

# record_verdict <file> — record_problems, with its reason in `why` (the
# caller's variable) and its status 0 or 1; a fault of the text rules is not a
# verdict on the record, so it refuses here (exit 1) in the main shell.
# WHY_REFUSED_CHAR is 1 after a verdict that the chosen_by holds a refused
# character (and only then), else 0: the callers choose their advice by it, never
# by what the reason says.
WHY_REFUSED_CHAR=0
record_verdict() {
  local rc=0
  WHY_REFUSED_CHAR=0
  why="$(record_problems "$1")" || rc=$?
  [ "$rc" -ne 2 ] || refuse "$why"
  if [ "$rc" -eq 4 ]; then WHY_REFUSED_CHAR=1; rc=1; fi
  return "$rc"
}

# gate_env <home> <command> [args...] — run a command in exactly the
# environment the edit gate is run in: `env -i` plus an ALLOWLIST, so nothing
# the caller exported steers the gate's process — not the variables that point git at
# another repository (GIT_REPO_VARS, and every other GIT_*), not
# GIT_CEILING_DIRECTORIES, not BASH_ENV or BASH_FUNC_* (code run in the gate's
# own shell before its first line), not CLAUDE_GATE_OVERRIDE (the record has no
# override; the marker is the only grant). What is let through is what the gate
# and git need to do their work: PATH, TMPDIR, the locale, and who is acting
# (RUNNER_ID, CLAUDE_SESSION_ID — the one-writer rule reads them). HOME is
# <home>; CLAUDE_CONFIG_DIR and XDG_CONFIG_HOME keep the values the real HOME
# gives them, so git's global configuration is the same whichever HOME the gate
# logs under. PATH is the caller's: this script finds jq and git by it too.
GATE_ENV_KEEP=(PATH TMPDIR LANG LANGUAGE RUNNER_ID CLAUDE_SESSION_ID)
REAL_HOME="${HOME:-/nonexistent}"
# DEFERRED: AB#1084 (R5, CR-1)
gate_env() {
  local home="$1" v; shift
  local -a keep=()
  for v in "${GATE_ENV_KEEP[@]}" $(compgen -v LC_ || true); do
    if [ -n "${!v+x}" ]; then keep+=("$v=${!v}"); fi
  done
  env -i ${keep[@]+"${keep[@]}"} HOME="$home" \
      CLAUDE_CONFIG_DIR="${CLAUDE_CONFIG_DIR:-$REAL_HOME/.claude}" \
      XDG_CONFIG_HOME="${XDG_CONFIG_HOME:-$REAL_HOME/.config}" \
      "$@"
}

# dry_home — the HOME a dry run of the edit gate logs under (so a dry run's
# refusal is evidence nowhere), set in DRY_HOME. It sees the user's own global
# git configuration through a link to ~/.gitconfig, and git reads the XDG and
# system configuration in both runs; so git's toplevel lookup answers as it
# will for the real write, but not exactly: what resolves against HOME (a
# relative include.path, a ~/-relative include or includeIf, ~/ in
# safe.directory or in the XDG config) resolves against this scratch HOME. That
# only ever errs toward refusing. It is no proof that `check` cannot say yes
# where `set-rung` refuses: the evidence log is not consulted here, and a
# ~/.jq is read only by the real write (CR-21).
DRY_HOME=""
dry_home() {
  [ -z "$DRY_HOME" ] || return 0
  scratch_dir
  DRY_HOME="$scratch/home"
  mkdir -p "$DRY_HOME" || refuse "cannot create a scratch HOME in $(clean "$scratch") — nothing was judged"
  if [ -e "$REAL_HOME/.gitconfig" ]; then
    ln -s "$REAL_HOME/.gitconfig" "$DRY_HOME/.gitconfig" \
      || refuse "cannot link the global git configuration into a scratch HOME — nothing was judged"
  fi
}

# gate_preconditions <toplevel> <home> — the ONE thing the edit gate's own
# verdict cannot tell this script: whether the toplevel it judged by is the
# repository this script means. The gate finds the toplevel of the record's
# directory with git; where git, in the gate's environment, names another one
# (or none), the gate judges another repository's declaration — and says
# DEFERRED: AB#1084 (R19, R21, CR-6, CR-9, CR-11, CR-12, CR-13)
# "allow", truthfully, about a path that is not this one. So, in the
# environment the gate runs in (gate_env, <home>), git must name <toplevel>.
# Everything else the gate can fail on (jq missing, a gate.json it cannot
# parse, a path it cannot resolve) it reports itself, as a `fault` verdict:
# this script keeps no copy of those conditions (they drifted: AB#1055).
gate_preconditions() {
  local top="$1" home="$2" d t tphys=""
  # The gate looks the toplevel up from the record's directory (its parent,
  # while .claude does not exist yet).
  d="$top/.claude"; [ -d "$d" ] || d="$top"
  t="$(cd -P "$d" 2>/dev/null && gate_env "$home" git rev-parse --show-toplevel 2>/dev/null)" || t=""
  if [ -n "$t" ]; then tphys="$(cd "$t" 2>/dev/null && pwd -P)" || tphys=""; fi
  if [ "$tphys" != "$top" ]; then
    gate_why="in the edit gate's environment git does not name $(clean "$top") as the toplevel of $(clean "$d") (it answers '$(san "$t")'), and where the gate finds no toplevel or another one it judges another repository's declaration"
    return 1
  fi
  return 0
}

# edit_gate_verdict <toplevel> <log-home> <tool> [<precondition-home>] — would
# the edit gate let an edit tool write <toplevel>/.claude/onboarding.json now?
# The gate itself is run, as Claude Code runs it, on a would-be Write of the
# record, with --verdict: its LAST stderr line is then one closed-vocabulary
# `VERDICT: allow|deny|fault <reason>`, and that line — not the exit code, which
# is 0 both for "allowed" and for "failed open" — is what is read, strictly:
#   0 allowed — `allow` with a reason that is a judgement of this path: no-gate
#     (the bootstrap: no gate.json exists at all), not-protected or marker-ok;
#   1 refused for want of the marker — `deny protected-no-marker`, the gate's
#     own `BLOCKED:` line in gate_why;
#   3 refused for another reason — any other `deny` (another runner holds the
#     workspace, a name that cannot be judged, a path in the release store,
#     ...): the gate's own `BLOCKED:` line in gate_why, and no advice about a
#     marker, which would misname it;
#   2 it could not be asked — everything else: a `fault`, an `allow` that is not
#     a judgement of this path, no verdict line or more than one, a line outside
#     the vocabulary, an exit code that disagrees with the line, the gate or its
#     library missing, the toplevel precondition not met.
# <log-home> is the HOME the gate logs under: the real one for a real write (a
# refusal is evidence), DRY_HOME for a dry run. <precondition-home> is the HOME
# the toplevel precondition is judged under (default <log-home>).
gate_why=""
edit_gate_verdict() {
  local top="$1" home="$2" tool="$3" phome="${4:-$2}" input out rc=0 blocked line n kind reason
  gate_why=""
  if [ ! -f "$EDIT_GATE" ] || [ ! -f "$HOOK_LIB" ]; then
    gate_why="the edit gate ($(clean "$EDIT_GATE")) or its library is missing"; return 2
  fi
  gate_preconditions "$top" "$phome" || return 2
  input="$(jq -nc --arg f "$top/$RECORD_REL" --arg t "$tool" '{tool_name: $t, tool_input: {file_path: $f}}')"
  out="$(cd "$top" && printf '%s' "$input" | gate_env "$home" bash --noprofile --norc "$EDIT_GATE" --verdict 2>&1 >/dev/null)" || rc=$?
  n="$(printf '%s\n' "$out" | grep -c '^VERDICT: ' || true)"
  line="$(printf '%s\n' "$out" | tail -n 1)"
  kind=""; reason=""
  if [ "$n" = 1 ] && [[ "$line" =~ ^VERDICT:\ (allow|deny|fault)\ ([a-z]+(-[a-z]+)*)$ ]]; then
    kind="${BASH_REMATCH[1]}"; reason="${BASH_REMATCH[2]}"
  fi
  case "$kind:$reason" in
    allow:no-path|allow:no-gate|allow:not-protected|allow:marker-ok|allow:outside-project|allow:override) ;;
    deny:protected-no-marker|deny:unjudged-name|deny:workspace-held|deny:unresolvable-path|deny:path-too-long|deny:override-authorization|deny:marker-write|deny:release-store|deny:no-jq-gated|deny:no-jq-path-bound|deny:no-jq-undecodable-path) ;;
    fault:no-jq|fault:path-unresolved|fault:no-toplevel|fault:bad-gate-json) ;;
    *) gate_why="the edit gate gave no usable verdict (exit $rc; it must end with exactly one 'VERDICT:' line of its closed vocabulary, and it ended with '$(san "$line")')"
       # An exit 2 is what a deny looks like, and what bash exits with on a
       # syntax error: with neither verdict nor BLOCKED line it is a crash.
       if [ "$rc" -eq 2 ] && ! printf '%s\n' "$out" | grep -q '^BLOCKED: '; then
         gate_why="the edit gate exited 2 without its BLOCKED: line and without a verdict — a crash, not a refusal ($(san "$line"))"
       fi
       return 2 ;;
  esac
  case "$kind:$rc" in
    allow:0|fault:0|deny:2) ;;
    *) gate_why="the edit gate's exit code ($rc) disagrees with its verdict ($kind $reason)"; return 2 ;;
  esac
  blocked="$(printf '%s\n' "$out" | sed -n 's/^BLOCKED: //p' | sed -n '1p')"
  case "$kind" in
    allow)
      case "$reason" in
        no-gate|not-protected|marker-ok) return 0 ;;
      esac
      gate_why="the edit gate allowed on grounds that are not a judgement of the record's path ($reason)"
      return 2 ;;
    deny)
      if [ -n "$blocked" ]; then gate_why="$(clean "$blocked" 400)"
      else gate_why="the edit gate denied the write ($reason) and gave no reason"; fi
      [ "$reason" = protected-no-marker ] && return 1
      return 3 ;;
    *)
      case "$reason" in
        no-jq) gate_why="jq is not on PATH in the edit gate's environment, and without it the edit gate cannot read a project's declaration, so it did not judge the record's path" ;;
        no-toplevel) gate_why="the edit gate found no git toplevel for the record, and where it finds none it allows every write" ;;
        bad-gate-json) gate_why="the edit gate cannot read .claude/gate.json as a JSON object with a protected list, and it allows every write it cannot parse" ;;
        *) gate_why="the edit gate could not judge the record's path ($reason) and allowed it by failing open" ;;
      esac
      return 2 ;;
  esac
}

# scratch_repo <name> <gate-file> [<marker>] — a throwaway git repository in
# the scratch directory whose .claude/gate.json is a copy of <gate-file> (and
# whose marker, when given, a copy of <marker>). Prints its physical path.
scratch_repo() {
  local d
  scratch_dir
  d="$scratch/$1"
  mkdir -p "$d/.claude" || return 1
  _git_clean init -q "$d" >/dev/null 2>&1 || return 1
  cp "$2" "$d/.claude/gate.json" || return 1
  if [ -n "${3:-}" ]; then cp "$3" "$d/.claude/wi-context.json" || return 1; fi
  (cd "$d" && pwd -P)
}

# resolve_repo — --repo must be the git toplevel, reached physically, its
# `.claude` (when it exists) a real directory inside it, and its gate.json (when
# it exists) not a symlink. Sets repo (physical), claude, record.
resolve_repo() {
  local phys top tphys cphys ctop
  [ -d "$repo" ] || refuse "$(clean "$repo") is not a directory"
  phys="$(cd "$repo" && pwd -P)" || refuse "$(clean "$repo") cannot be entered"
  top="$(_git_clean -C "$phys" rev-parse --show-toplevel 2>/dev/null)" || top=""
  [ -n "$top" ] || refuse "$(clean "$repo") is not inside a git work tree — the record belongs at a repository's toplevel"
  tphys="$(cd "$top" && pwd -P)" || refuse "the toplevel of $(clean "$repo") cannot be entered"
  if [ "$phys" != "$tphys" ]; then
    refuse "$(clean "$repo") is not the repository's toplevel ($(clean "$tphys")) — pass --repo $(clean "$tphys"); a record anywhere else is one the edit gate and every later onboarding ignore"
  fi
  repo="$phys"
  claude="$repo/.claude"
  record="$repo/$RECORD_REL"
  if [ -L "$claude" ]; then
    refuse "$(clean "$claude") is a symlink — the record and the declaration are never read or written through one"
  fi
  if [ -e "$claude" ]; then
    [ -d "$claude" ] || refuse "$(clean "$claude") is not a directory"
    cphys="$(cd "$claude" && pwd -P)" || refuse "$(clean "$claude") cannot be entered"
    [ "$cphys" = "$repo/.claude" ] || refuse "$(clean "$claude") resolves to $(clean "$cphys"), outside the repository — refused"
    # The edit gate takes the toplevel of the record's own directory. A .claude
    # that is a repository of its own — a nested `git init`, a submodule, a
    # .git file or directory planted in it — would have the gate look for
    # .claude/.claude/gate.json, find none, and allow every write (R25, SR-16).
    if [ -e "$claude/.git" ] || [ -L "$claude/.git" ]; then
      refuse "$(clean "$claude") holds a .git of its own (a nested repository or a submodule), so the edit gate would judge the record by a gate.json inside it — refused; .claude must be a plain directory of $(clean "$repo")"
    fi
    ctop="$(_git_clean -C "$claude" rev-parse --show-toplevel 2>/dev/null)" || ctop=""
    if [ -n "$ctop" ]; then ctop="$(cd "$ctop" 2>/dev/null && pwd -P)" || ctop=""; fi
    if [ "$ctop" != "$repo" ]; then
      refuse "git names '$(san "$ctop")', not $(clean "$repo"), as the toplevel of $(clean "$claude"), so the edit gate would judge the record by another repository's gate.json — refused"
    fi
  fi
  # The edit gate and the resolver would both follow it, so the posture — and
  # the floor — would come from a file outside the repository's review.
  if [ -L "$claude/gate.json" ]; then
    refuse "$(clean "$claude/gate.json") is a symlink — the declaration is never read through one; replace it with the file itself, under a tracked work item"
  fi
}

# read_record — validate an existing record and read its choice. A record that
# exists must be valid before anything reads a rung out of it: an unreadable
# record is repaired, never overwritten, because the rung it holds is what
# decides whether a new choice lowers it.
read_record() {
  local why
  existing=0; recorded=""; rec_level=0; recorded_by=""; recorded_at=""; harness_rel=""
  if [ -e "$record" ] || [ -L "$record" ]; then
    existing=1
    if ! record_verdict "$record"; then
      if [ "$WHY_REFUSED_CHAR" -eq 1 ]; then
        # Fail-closed, and not mended by guessing: the record is neither
        # rewritten nor read as no floor. An older writer kept characters the
        # rules now refuse, so what was committed is what is refused.
        refuse "$(clean "$record") $why — nothing is lowered and it is never overwritten. Restore it from version control, or repair it under a tracked work item. A record written before this rule can hold such a character, and restoring it will not help when HEAD holds the same bytes: then re-record the choice under a tracked work item, by repairing chosen_by in .claude/onboarding.json (without that character), and commit it. Deleting it is no remedy, because that erases the recorded rung, and the record is a protected path"
      fi
      refuse "$(clean "$record") $why — it is never overwritten. Restore it from version control, or repair it under a tracked work item; deleting it is no remedy, because that erases the recorded rung, and the record is a protected path"
    fi
    harness_rel="$(jq -r '.harness_release' "$record")"
    if jq -e 'has("governance")' "$record" >/dev/null 2>&1; then
      recorded="$(jq -r '.governance.rung' "$record")"
      recorded_by="$(jq -r '.governance.chosen_by' "$record")"
      recorded_at="$(jq -r '.governance.chosen_at' "$record")"
      rec_level="$(rung_level "$recorded")"
    fi
  fi
}

# gate_posture <resolver output> — sets gp_gated, gp_profile, gp_source and
# gp_level: what that gate.json ENFORCES. Gated with an explicit profile: that
# profile. Gated without one: the resolver's most-governed default. Not gated
# (no protected path), whatever its `governance` key says: the edit gate is
# off, so `ungated`, R0 — the record never names a rung the edit gate does not
# enforce, and a true `ungated` is not mistaken for a lowering.
# "Gated" is the resolver's word, and the resolver refuses a `protected` array
# that holds anything but non-empty strings without control characters, so a
# gated answer here always means at least one glob — the edit gate's own
# reading (SR-19, SR-4).
gate_posture() {
  local gated_raw
  gated_raw="$(printf '%s' "$1" | jq -r '.gated // false')"
  gp_profile="$(printf '%s' "$1" | jq -r '.profile // ""')"
  gp_source="$(printf '%s' "$1" | jq -r '.profile_source // "none"')"
  gp_gated=false
  [ "$gated_raw" = true ] && gp_gated=true
  if [ "$gp_gated" != true ]; then
    gp_profile="$UNGATED"; gp_source="none"; gp_level=0
    return 0
  fi
  gp_level="$(rung_level "$gp_profile")" || return 1
}

# read_posture — what the WORKING gate.json declares, through the resolver.
#   declared_rung: the rung the declaration puts the repo on — `ungated` with no
#                  gate.json or no protected path, the profile when it is gated
#                  and `governance` is explicit, EMPTY for a gated file that
#                  omits it;
#   eff_rung / eff_level: what is enforced today (for a gated file without the
#                  key, the resolver's most-governed default);
#   dials_profile / dials_source: the resolver's own `profile` and
#                  `profile_source`. For a repository that is not gated they
#                  are NOT `ungated`: the resolver answers its most-governed
#                  default (or the `governance` a gate.json with no protected
#                  path declares). They name a profile, not what is enforced:
#                  a `dials` override in gate.json moves a dial off it.
#   dials_json / deviations_json / warnings_json: the resolver's own `dials`
#                  (each dial's value, source, profile_value, deviation),
#                  `deviations` and `warnings` (invisible characters removed
#                  from the text) — what a consumer of
#                  the resolver reads. Read, for a repository with no
#                  gate.json, only when WANT_DIALS=1 (show), so no other
#                  command starts another resolver run; for one with a
#                  gate.json, from the run read_posture makes anyway.
WANT_DIALS=0
dials_profile=""; dials_source=""
dials_json="{}"; deviations_json="[]"; warnings_json="[]"

# read_dials <resolver output> — set the dials_* variables from the resolver's
# own answer. Read through _rec_jq (a jq started with a HOME that holds no .jq),
# and failing closed: an answer with no usable profile is a refusal, never an
# empty dial; and for show (WANT_DIALS=1), so is one whose dials, deviations or
# warnings are not an object, an array and an array of strings. A warning can
# carry the repository's path as the resolver was given it, so its text rules
# (rec_clean) are applied to each; nothing else is changed.
read_dials() {
  dials_profile="$(printf '%s' "$1" | _rec_jq -r '.profile // ""')" \
    && dials_source="$(printf '%s' "$1" | _rec_jq -r '.profile_source // ""')" \
    && [ -n "$dials_profile" ] && [ -n "$dials_source" ] \
    || refuse "the governance resolver's answer for $(clean "$repo") names no profile — nothing was judged"
  [ "$WANT_DIALS" -eq 1 ] || return 0
  dials_json="$(printf '%s' "$1" | _rec_jq -c 'if (.dials | type) == "object" then .dials else empty end')" \
    && deviations_json="$(printf '%s' "$1" | _rec_jq -c 'if (.deviations | type) == "array" then .deviations else empty end')" \
    && warnings_json="$(printf '%s' "$1" | _rec_jq -c "$JQ_DEFS"'if (.warnings | type) == "array" and all(.warnings[]; type == "string") then .warnings | map(rec_clean) else empty end')" \
    && [ -n "$dials_json" ] && [ -n "$deviations_json" ] && [ -n "$warnings_json" ] \
    || refuse "the governance resolver's answer for $(clean "$repo") has no dials, deviations or warnings — nothing was judged"
}
read_posture() {
  local g="$claude/gate.json" posture
  gate_present=0; gated=false; declared_rung="$UNGATED"; eff_rung="$UNGATED"; eff_level=0
  posture_source="none"; dials_profile=""; dials_source=""
  dials_json="{}"; deviations_json="[]"; warnings_json="[]"
  if [ -e "$g" ] || [ -L "$g" ]; then
    gate_present=1
    if ! posture="$(run_resolver --repo "$repo" 2>/dev/null)"; then
      refuse "$(clean "$g") cannot be resolved — fix the declaration before choosing a rung (run: bash $(clean "$RESOLVER") --repo $(clean "$repo") — it names the problem)"
    fi
    read_dials "$posture"
    gate_posture "$posture" || refuse "$(clean "$g") resolves to '$(san "$gp_profile")', which the vocabulary does not hold"
    gated="$gp_gated"; eff_rung="$gp_profile"; eff_level="$gp_level"; posture_source="$gp_source"
    if [ "$gated" = true ] && [ "$posture_source" != declared ]; then
      declared_rung=""
    else
      declared_rung="$eff_rung"
    fi
  elif [ "$WANT_DIALS" -eq 1 ]; then
    if ! posture="$(run_resolver --repo "$repo" 2>/dev/null)"; then
      refuse "the governance resolver cannot report the dials of $(clean "$repo") — nothing was judged"
    fi
    read_dials "$posture"
  fi
}

# head_state — HEAD's commit (head_commit), or empty for an unborn branch (a
# repository with no commit yet, where nothing is committed). Any other answer
# git gives — a broken ref, a missing object — is a refusal: a HEAD that cannot
# be read is not a HEAD with nothing in it.
head_commit=""
head_state() {
  local ref out loose why="HEAD does not name a commit"
  if head_commit="$(_git_clean -C "$repo" rev-parse -q --verify 'HEAD^{commit}' 2>/dev/null)"; then
    return 0
  fi
  head_commit=""
  # Unborn only when HEAD names a branch git does not have AT ALL: no loose ref
  # file, and nothing for-each-ref lists or calls broken. A branch that exists
  # but does not resolve is an error.
  if ref="$(_git_clean -C "$repo" symbolic-ref -q HEAD 2>/dev/null)" && [ -n "$ref" ]; then
    loose="$(_git_clean -C "$repo" rev-parse --git-path "$ref" 2>/dev/null)" || loose=""
    case "$loose" in ''|/*) ;; *) loose="$repo/$loose" ;; esac
    if [ -n "$loose" ] && { [ -e "$loose" ] || [ -L "$loose" ]; }; then
      why="the branch $ref exists but does not resolve to a commit"
    elif out="$(LC_ALL=C _git_clean -C "$repo" for-each-ref --format='%(refname)' "$ref" 2>&1)"; then
      case "$out" in
        *"$ref"*|*broken*) why="the branch $ref exists but does not resolve to a commit" ;;
        *) return 0 ;;   # unborn: the branch HEAD names does not exist yet
      esac
    fi
  fi
  refuse "HEAD of $(clean "$repo") cannot be read — the committed record and declaration are part of the floor, so nothing is judged without them ($(san "$why"))"
}

# match_entries <tree-ish> <name> [<name> ...] — set MATCHES to the entries of
# <tree-ish> named <name> (one of them), one `<name>\t<mode> <type> <object>`
# line each, <name> as asked, and MATCH_EXACT to 1 for an entry whose bytes ARE
# one of the names asked and 0 for one that matches only after folding. A name
# in a committed tree is exact bytes, so it is compared exactly, except for
# letter case: on a case-insensitive filesystem (macOS's default) a committed
# .Claude/Gate.json checks out as the very file the edit gate reads as
# .claude/gate.json, and on a case-sensitive one counting it can only raise the
# floor, never lower it. The folding is ASCII case plus the few non-ASCII code
# points whose Unicode case folding (CaseFolding.txt) is a single ASCII letter,
# which APFS folds onto that letter too: U+017F LATIN SMALL LETTER LONG S -> s
# and U+212A KELVIN SIGN -> k (a committed gate.jſon is the file gate.json on
# macOS; SR-23, CR-30). That is the whole list — the others, such as U+0130,
# fold to two characters or only in Turkic tailoring — and the jq below is one
# place to look. Other non-ASCII names are never folded here (CR-22): the edit
# gate's fold-aware comparison judges names that do not exist yet, and as a
# matcher of committed names it took any non-ASCII name for any other, so an
# unrelated committed file was judged as a record and onboarding refused.
# A name git prints that is not UTF-8 reaches jq with replacement characters,
# which no ASCII name matches.
# One git and one jq process per tree, whatever its size (CR-28). Runs in the
# main shell, so a tree git cannot list is a refusal, never an empty list.
MATCHES=()
MATCH_EXACT=()
# The one jq definition of the folding, used wherever committed names are matched.
# DEFERRED: AB#1086 (R5 fold-list-brittle)
FOLD_JQ='def ascii_fold: explode | map(if . == 383 then 115 elif . == 8490 then 107 else . end) | implode;'
match_entries() {
  local tree="$1" out line
  shift
  MATCHES=(); MATCH_EXACT=()
  out="$(_git_clean -C "$repo" ls-tree -z "$tree" 2>/dev/null \
    | jq -Rrs --arg want "$*" "$FOLD_JQ"'
        ($want | split(" ")) as $w
        | split("\u0000")[] | select(length > 0)
        | index("\t") as $i | select($i != null)
        | .[$i + 1:] as $raw
        | ($raw | ascii_fold | ascii_downcase) as $name
        | select(any($w[]; . == $name))
        | "\($name)\t\(.[:$i])\t\(if any($w[]; . == $raw) then 1 else 0 end)"')" \
    || refuse "the committed tree $(san "$tree") of $(clean "$repo") cannot be listed — the floor is not judged without it"
  local IFS='
'
  for line in $out; do
    MATCHES+=("${line%"$TAB"?}")
    MATCH_EXACT+=("${line##*"$TAB"}")
  done
}

# committed_blob <mode type object> <what> <ref> — copy the committed file into
# the scratch directory (which must already exist) and set BLOB to its path.
# Anything but a regular file is refused: the working copy of either file is
# never a symlink or a directory either.
BLOB=""
committed_blob() {
  local mode type obj
  mode="${1%% *}"; type="${1#* }"; obj="${type#* }"; type="${type%% *}"
  case "$mode $type" in
    "100644 blob"|"100755 blob") ;;
    *) refuse "the committed $2 ($(san "$3")) is not a regular file (mode $(san "$mode"), $(san "$type")) — it cannot be judged, and the floor is not judged without it" ;;
  esac
  BLOB="$(mktemp "$scratch/head.XXXXXX")" || refuse "cannot create a scratch file — nothing was judged"
  _git_clean -C "$repo" cat-file blob "$obj" >"$BLOB" 2>/dev/null \
    || refuse "the committed $2 ($(san "$3")) cannot be read — the floor is not judged without it"
}

# fs_folds_case — whether the repository's own filesystem folds letter case,
# probed once and read-only: its .git answers to the name .GIT only where it
# does. A committed name that matches .claude only after folding checks out as
# .claude there, and as a different file anywhere else.
FS_FOLDS=""
fs_folds_case() {
  if [ -z "$FS_FOLDS" ]; then
    if [ "$repo/.GIT" -ef "$repo/.git" ]; then FS_FOLDS=1; else FS_FOLDS=0; fi
  fi
  [ "$FS_FOLDS" = 1 ]
}

# committed_refs — COMMITS, a file of `<commit>\t<name>` rows, one per DISTINCT
# commit the committed floor is read from, in the order that decides which name
# a tie gets, and NCOMMITS, their number. The sources, in that order:
#   1. HEAD;
#   2. every ref there is — local branches, remote-tracking branches, tags,
#      anything under refs/ (refs/stash, refs/notes and refs/replace are not
#      history of the project and are left out) — and the HEAD of every other
#      worktree, each named by what it is;
#   3. every commit a ref or a HEAD was MOVED OFF, read from the reflogs (HEAD's,
#      each ref's and every worktree's HEAD's) — the commits named there that no
#      ref above reaches — named by their own id.
# Whoever can switch branches, reset one, delete one or fetch over one can
# choose what any ref names, and `git reset --hard <earlier>` or `git checkout
# -B <name> <earlier>` leaves the higher floor on no ref at all, only in the
# reflog; so the floor is not HEAD's alone, nor the tips' (CR-23, SR-18, R31,
# SR-1, CR-1). A commit a ref has simply been moved FORWARD from is not read:
# it is an ancestor of what the ref names now, and what is committed since is
# what counts — a lowering made by a commit.
# A ref git cannot read — one it ignores as broken, one naming an object it does
# not hold, a branch or origin/HEAD that is not a commit — and a graft file
# (info/grafts, which rewrites parent links) are refusals, never a
# ref with nothing in it. A tag (or other ref) that names a tree or a blob has no
# history and is skipped. An unborn HEAD in a repository with nothing to read
# is a brand-new repository (nothing is committed, so no floor from it) only when
# it has no ref, no HEAD reflog and no commit object at all; with any of them it
# is a refusal. A detached HEAD that is the only thing there is to read is a
# refusal too: the history it was detached from is not shown.
# The reads are batched (one git process per kind of question, whatever the
# number of refs; no argument list grows with it) and de-duplicated with sort
# and awk (SR-6).
COMMITS=""
NCOMMITS=0

# git_dirs — set GITC (the COMMON git directory, absolute), GITD (this worktree's
# own, absolute) and REFFMT (files|reftable). The reflogs are read from GITC and
# from every worktree's directory under it, never from "the current worktree's
# view": whichever worktree --repo names, the answer is the same (R8, SR-7).
GITC=""; GITD=""; REFFMT=files
git_dirs() {
  local c d
  [ -z "$GITC" ] || return 0
  c="$(_git_clean -C "$repo" rev-parse --git-common-dir 2>/dev/null)" || c=""
  d="$(_git_clean -C "$repo" rev-parse --git-dir 2>/dev/null)" || d=""
  [ -n "$c" ] && [ -n "$d" ] \
    || refuse "the git directory of $(clean "$repo") cannot be found — the reflogs are not read, and the floor is not judged without them"
  case "$c" in /*) ;; *) c="$repo/$c" ;; esac
  case "$d" in /*) ;; *) d="$repo/$d" ;; esac
  GITC="$c"; GITD="$d"
  # The format is asked of git; a git that cannot answer (older than 2.46) or a
  # repository that holds a reftable directory is read as reftable, never as
  # "no reflog files, so no reflogs".
  # A format this script does not know is a refusal, not "no reflog files".
  REFFMT=files
  d="$(_git_clean -C "$repo" rev-parse --show-ref-format 2>/dev/null || true)"
  case "$d" in
    reftable) REFFMT=reftable ;;
    ''|files|--show-ref-format) if [ -d "$GITC/reftable" ]; then REFFMT=reftable; fi ;;
    *) refuse "$(clean "$repo") stores its refs in a format ($(san "$d")) this script cannot read the reflogs of — the floor is not judged without them" ;;
  esac
}

# reflog_collect <dir> <list> — append to <list> (NUL-separated) every file under
# the reflog directory <dir>. A directory that cannot be listed, and anything in
# it that is not a regular file (a symlink, a fifo), is a refusal: a reflog that
# cannot be read hides what it holds (SR-8).
reflog_collect() {
  local root="$1" out="$2" err="$scratch/rl.err" odd
  [ -e "$root" ] || [ -L "$root" ] || return 0
  odd="$(find "$root" ! -type d ! -type f -print -quit 2>"$err")" \
    || refuse "the reflogs under $(clean "$root") cannot be listed ($(san "$(head -n 1 "$err")")) — a reflog git cannot read hides what it holds, and the floor is not judged without it"
  [ -z "$odd" ] \
    || refuse "$(san "$odd") is not a regular file, and it sits among the reflogs of $(clean "$repo") — a reflog that cannot be read hides what it holds, and the floor is not judged without it"
  find "$root" -type f -print0 >>"$out" 2>"$err" \
    || refuse "the reflogs under $(clean "$root") cannot be listed ($(san "$(head -n 1 "$err")")) — a reflog git cannot read hides what it holds, and the floor is not judged without it"
}

# reflog_rows — `<class>\t<name>\t<id>` rows on stdout, one per commit id (old or
# new) named in any reflog git keeps, whichever worktree --repo names:
#   class `ref`  — the reflog of a ref under refs/ (not refs/stash, refs/notes,
#                  refs/replace), <name> the ref;
#   class `head` — the reflog of a worktree's HEAD (the main one's and every
#                  linked one's) or of a per-worktree ref, <name> is `-`.
# The files backend keeps them as plain files, which are read as files because
# `git reflog show HEAD` fails on an unborn HEAD — the very state an orphan
# checkout leaves: the common directory's logs/ (the main worktree's HEAD and
# every shared ref), logs/ of every worktrees/<id>, and this worktree's own.
# The reftable backend has no such files and is asked through git, from the
# common directory (so the answer does not depend on the worktree --repo names):
# `reflog show --all` for the refs and the HEADs it lists, and `rev-list --reflog
# --no-walk` — which reads every reflog, an unborn HEAD's included — for the ids.
# Run in the main shell, never in a pipeline: a refusal here ends the script.
# A reflog that cannot be read, a line that is not `<old> <new> ...`, an object
# a reflog names that the repository does not hold, a word git says about it —
# each is a refusal, never "nothing there" (SR-8).
reflog_rows() {
  local list="$scratch/rl.list" err="$scratch/rl.err" d dirs="$scratch/rl.dirs" rc
  git_dirs
  if [ "$REFFMT" = reftable ]; then
    : >"$err"
    _git_clean --git-dir="$GITC" reflog show --all --format='%H %gD' >"$scratch/rl.show" 2>"$err" \
      || refuse "the reflogs of $(clean "$repo") cannot be read ($(san "$(head -n 1 "$err")")) — the floor is not judged without them"
    [ ! -s "$err" ] || refuse "the reflogs of $(clean "$repo") cannot be read ($(san "$(head -n 1 "$err")")) — the floor is not judged without them"
    # shellcheck disable=SC2016  # the awk program's $1 is awk's, not the shell's
    awk '
      function hexid(s) { return length(s) >= 40 && length(s) <= 64 && s ~ /^[0-9a-f]+$/ }
      NF != 2 || !hexid($1) { bad = 1; exit 2 }
      { d = $2; sub(/@\{[0-9]+\}$/, "", d)
        if (d == "refs/stash" || d ~ /^refs\/(replace|notes)\//) next
        if ($1 ~ /^0+$/) next
        if (index(d, "refs/") == 1) print "ref\t" d "\t" $1; else print "head\t-\t" $1 }' "$scratch/rl.show" \
      || refuse "a reflog of $(clean "$repo") holds a line git does not write — the floor is not judged without it"
    : >"$err"
    rc=0
    LC_ALL=C _git_clean --git-dir="$GITC" rev-list --reflog --no-walk >"$scratch/rl.walk" 2>"$err" || rc=$?
    # A repository with no reflog entry at all leaves rev-list nothing to walk: it
    # prints its usage and exits 129. That, and only that, is "no reflog" (R12,
    # SR-17); every other failure is a refusal.
    if reflog_none "$rc" "$(head -c 1 "$scratch/rl.walk")" "$(head -n 1 "$err")"; then
      : >"$err"
    elif [ "$rc" != 0 ]; then
      refuse "the reflogs of $(clean "$repo") cannot be read ($(san "$(head -n 1 "$err")")) — the floor is not judged without them"
    fi
    # git only WARNS of a reflog that names a pruned commit, and goes on.
    [ ! -s "$err" ] || refuse "a reflog of $(clean "$repo") cannot be read ($(san "$(head -n 1 "$err")")) — the floor is not judged without it"
    # shellcheck disable=SC2016
    awk '
      function hexid(s) { return length(s) >= 40 && length(s) <= 64 && s ~ /^[0-9a-f]+$/ }
      !hexid($1) { exit 2 }
      { print "head\t-\t" $1 }' "$scratch/rl.walk" \
      || refuse "the reflogs of $(clean "$repo") cannot be read — the floor is not judged without them"
    return 0
  fi
  : >"$list"
  reflog_collect "$GITC/logs" "$list"
  if ! [ "$GITD" -ef "$GITC" ]; then reflog_collect "$GITD/logs" "$list"; fi
  if [ -e "$GITC/worktrees" ] || [ -L "$GITC/worktrees" ]; then
    find "$GITC/worktrees" -mindepth 2 -maxdepth 2 -name logs -print0 >"$dirs" 2>"$err" \
      || refuse "the worktrees of $(clean "$repo") cannot be listed ($(san "$(head -n 1 "$err")")) — their reflogs are not read, and the floor is not judged without them"
    while IFS= read -r -d '' d; do reflog_collect "$d" "$list"; done <"$dirs"
  fi
  [ -s "$list" ] || return 0
  # shellcheck disable=SC2016  # the awk program's $1 is awk's, not the shell's
  xargs -0 awk -v cpre="$GITC/logs/" -v wpre="$GITC/worktrees/" '
    function hexid(s) { return length(s) >= 40 && length(s) <= 64 && s ~ /^[0-9a-f]+$/ }
    function skip(r) { return r == "refs/stash" || r ~ /^refs\/(replace|notes)\// }
    { f = FILENAME; cls = "head"; nm = "-"
      if (index(f, cpre) == 1) {
        rel = substr(f, length(cpre) + 1)
        if (skip(rel)) next
        if (index(rel, "refs/") == 1) { cls = "ref"; nm = rel }
      } else if (index(f, wpre) == 1) {
        rest = substr(f, length(wpre) + 1); n = index(rest, "/"); rest = substr(rest, n + 1)
        if (index(rest, "logs/") == 1 && skip(substr(rest, 6))) next
      }
      if (NF == 0) next
      if (!hexid($1) || !hexid($2)) { print "a reflog line git does not write, in " f > "/dev/stderr"; exit 2 }
      for (i = 1; i <= 2; i++) if ($i !~ /^0+$/) print cls "\t" nm "\t" $i }' <"$list" 2>"$err" \
    || refuse "a reflog of $(clean "$repo") cannot be read ($(san "$(head -n 1 "$err")")) — a reflog that cannot be read hides what it holds, and the floor is not judged without it"
}

# reflog_none <rc> <stdout> <first line of stderr> — status 0 when `git rev-list
# --reflog --no-walk` said, in so many words, that there is nothing to walk: exit
# 129 with git's usage (run under LC_ALL=C) and nothing on stdout. A 129 that is a
# signal (SIGHUP) prints no usage, so it is not mistaken for it. The ask is not
# whether `reflog show --all` is empty: it lists no unborn HEAD's reflog, which
# can hold the only commit there is.
reflog_none() {
  [ "$1" = 129 ] && [ -z "$2" ] && [[ "$3" == "usage: git rev-list"* ]]
}

# reflog_exists — status 0 when any reflog of this repository holds an entry,
# asked without a scratch directory (it is used before one is made). An error is
# a refusal.
reflog_exists() {
  local o d rc=0
  git_dirs
  if [ "$REFFMT" = reftable ]; then
    o="$(LC_ALL=C _git_clean --git-dir="$GITC" rev-list --reflog --no-walk 2>&1)" || rc=$?
    # Nothing to walk is "no reflog" (R12, SR-17); any other failure is a refusal.
    if reflog_none "$rc" "" "${o%%$'\n'*}"; then return 1; fi
    [ "$rc" = 0 ] \
      || refuse "the reflogs of $(clean "$repo") cannot be read — the floor is not judged without them"
    [ -n "$o" ]
    return
  fi
  o="$(
    for d in "$GITC/logs" "$GITD/logs"; do
      if [ -e "$d" ] || [ -L "$d" ]; then find "$d" -type f -size +0c -print -quit 2>&1 || echo "find: failed"; fi
    done
  )"
  [ -n "$o" ] || return 1
  case "$o" in
    "$GITC/logs/"*|"$GITD/logs/"*) return 0 ;;
  esac
  refuse "the reflogs of $(clean "$repo") cannot be read ($(san "$o")) — the floor is not judged without them"
}

# repo_has_history — status 0 when the repository shows any sign of earlier work:
# a ref, a reflog or a commit object. Sets HIST_REF/HIST_LOG/HIST_COMMIT (1 or
# empty) for the message. A brand-new repository has none of the three. A
# question git cannot answer is a refusal, never "no" (SR-8).
HIST_REF=""; HIST_LOG=""; HIST_COMMIT=""
repo_has_history() {
  local o rc=0
  HIST_REF=""; HIST_LOG=""; HIST_COMMIT=""
  o="$(_git_clean -C "$repo" for-each-ref --count=1 --format='%(refname)' 2>/dev/null)" \
    || refuse "the refs of $(clean "$repo") cannot be listed — the floor is not judged without them"
  [ -z "$o" ] || HIST_REF=1
  # `reflog exists`: 0 it does, 1 it does not; anything else is git failing.
  _git_clean -C "$repo" reflog exists HEAD >/dev/null 2>&1 || rc=$?
  case "$rc" in
    0) HIST_LOG=1 ;;
    1) if reflog_exists; then HIST_LOG=1; fi ;;
    *) refuse "the reflog of HEAD in $(clean "$repo") cannot be read — the floor is not judged without it" ;;
  esac
  # Every object, read to the end: an early exit would hand git a SIGPIPE, which
  # is indistinguishable from a git that failed (pipefail).
  o="$(_git_clean -C "$repo" cat-file --batch-all-objects --batch-check='%(objecttype)' 2>/dev/null \
    | awk '$1 == "commit" { f = 1 } END { if (f) print "yes" }')" \
    || refuse "the objects of $(clean "$repo") cannot be listed — the floor is not judged without them"
  [ -z "$o" ] || HIST_COMMIT=1
  [ -n "$HIST_REF$HIST_LOG$HIST_COMMIT" ]
}

# moved_off_commits — append to COMMITS, named by their own id, the commits a ref
# or a HEAD was MOVED OFF, read from every reflog git keeps (reflog_rows):
#   * from a HEAD's reflog (any worktree's): a commit that no tip reaches. A HEAD
#     is where the worktree stood, whichever branch it was on, so its reflog is
#     read against all the tips;
#   * from a ref's own reflog: a commit that is not the ref's current value and
#     not an ancestor of it — whatever ELSE reaches it. A ref that was reset or
#     re-pointed off a commit held it; another ref, a stash or a detached HEAD
#     that descends from the commit does not undo that for this ref (SR-9). The
#     floor falls only once the lowering is a commit on every ref that held the
#     rung, which is what the docs say. A ref whose reflog remains though the ref
#     is gone holds nothing now, so everything its reflog names counts.
# A commit that is exactly some tip is already read as that tip. Should rev-list
# fail (a parent that is not there), every candidate is read — the safe side.
# One git process per distinct current value among the refs that have a
# candidate, never one per ref: a ref that was only moved forward has none (SR-6).
# An object a reflog names that the repository does not hold is a refusal (SR-8).
moved_off_commits() {
  local raw="$scratch/log.raw" ids="$scratch/log.ids" types="$scratch/log.types"
  local pids="$scratch/log.pids" peel="$scratch/log.peel" map="$scratch/log.map"
  local rows="$scratch/log.rows" lc="$scratch/log.commits" gone="$scratch/log.gone"
  local moved="$scratch/log.moved" per="$scratch/log.per" ts="$scratch/log.ts"
  local grp="$scratch/log.grp" grpgone="$scratch/log.grpgone" o id rest T
  reflog_rows >"$raw"
  [ -s "$raw" ] || return 0
  cut -f3 "$raw" | LC_ALL=C sort -u >"$ids" \
    || refuse "the reflogs of $(clean "$repo") cannot be read — the floor is not judged without them"
  _git_clean -C "$repo" cat-file --batch-check='%(objectname) %(objecttype)' <"$ids" >"$types" 2>/dev/null \
    || refuse "the objects the reflogs of $(clean "$repo") name cannot be looked up — the floor is not judged without them"
  [ "$(wc -l <"$types")" -eq "$(wc -l <"$ids")" ] \
    || refuse "the objects the reflogs of $(clean "$repo") name cannot be looked up — the floor is not judged without them"
  o="$(awk '$2 == "missing" { print $1; exit }' "$types")"
  [ -z "$o" ] \
    || refuse "a reflog of $(clean "$repo") names the object $(san "$o"), which the repository does not hold — a reflog that names what cannot be read hides what it holds, and the floor is not judged without it"
  # A commit is itself; a tag object is the commit it peels to; a tag of a tree
  # or a blob has no history (and an object that is not there was refused above).
  awk '$2 == "commit" || $2 == "tag" { print $1 }' "$types" >"$pids"
  : >"$map"
  if [ -s "$pids" ]; then
    sed 's/$/^{commit}/' "$pids" \
      | _git_clean -C "$repo" cat-file --batch-check='%(objectname) %(objecttype)' >"$peel" 2>/dev/null \
      || refuse "the commits the reflogs of $(clean "$repo") name cannot be looked up — the floor is not judged without them"
    [ "$(wc -l <"$peel")" -eq "$(wc -l <"$pids")" ] \
      || refuse "the commits the reflogs of $(clean "$repo") name cannot be looked up — the floor is not judged without them"
    paste -d "$TAB" "$pids" "$peel" >"$map"
    while IFS="$TAB" read -r -u 4 id rest; do
      case "$rest" in
        *" commit") ;;
        *) _git_clean -C "$repo" cat-file -e "$id^{}" 2>/dev/null \
             || refuse "a reflog of $(clean "$repo") names the object $(san "$id"), which cannot be read — the floor is not judged without it" ;;
      esac
    done 4<"$map"
  fi
  awk -F'\t' '
    NR == FNR { split($2, a, " "); if (a[2] == "commit") m[$1] = a[1]; next }
    ($3 in m) { print $1 "\t" $2 "\t" m[$3] }' "$map" "$raw" >"$rows" \
    || refuse "the reflogs of $(clean "$repo") cannot be read — the floor is not judged without them"
  cut -f3 "$rows" | LC_ALL=C sort -u >"$lc" \
    || refuse "the reflogs of $(clean "$repo") cannot be read — the floor is not judged without them"
  [ -s "$lc" ] || return 0
  # Against all the tips: what no ref (and no worktree's HEAD) reaches.
  if { cat "$lc"; awk -F'\t' '{ print "^" $1 }' "$COMMITS"; } \
       | _git_clean -C "$repo" rev-list --stdin >"$gone" 2>/dev/null; then
    awk 'NR == FNR { g[$1] = 1; next } ($1 in g) { print $1 }' "$gone" "$lc" >"$moved"
  else
    cp "$lc" "$moved"
  fi
  # Against the ref's own value: `<its current commit>\t<a commit its reflog names>`
  # for what is neither that value, nor some tip, nor already moved off.
  awk -F'\t' '
    FILENAME == ARGV[1] { tipof[$2] = $1; istip[$1] = 1; next }
    FILENAME == ARGV[2] { mv[$1] = 1; next }
    $1 == "ref" { c = $3; t = ($2 in tipof) ? tipof[$2] : "-"
                  if (c == t || (c in istip) || (c in mv)) next
                  print t "\t" c }' "$COMMITS.tips" "$moved" "$rows" | LC_ALL=C sort -u >"$per" \
    || refuse "the reflogs of $(clean "$repo") cannot be read — the floor is not judged without them"
  awk -F'\t' '$1 == "-" { print $2 }' "$per" >>"$moved"
  awk -F'\t' '$1 != "-" { print $1 }' "$per" | LC_ALL=C sort -u >"$ts" \
    || refuse "the reflogs of $(clean "$repo") cannot be read — the floor is not judged without them"
  while IFS= read -r -u 4 T; do
    awk -F'\t' -v t="$T" '$1 == t { print $2 }' "$per" >"$grp"
    if { cat "$grp"; printf '^%s\n' "$T"; } | _git_clean -C "$repo" rev-list --stdin >"$grpgone" 2>/dev/null; then
      awk 'NR == FNR { g[$1] = 1; next } ($1 in g) { print $1 }' "$grpgone" "$grp" >>"$moved"
    else
      cat "$grp" >>"$moved"
    fi
  done 4<"$ts"
  LC_ALL=C sort -u "$moved" | awk '{ print $1 "\t" $1 }' >>"$COMMITS" \
    || refuse "the reflogs of $(clean "$repo") cannot be read — the floor is not judged without them"
  awk -F'\t' '!s[$1]++' "$COMMITS" >"$COMMITS.d" && mv -f "$COMMITS.d" "$COMMITS"
}

committed_refs() {
  local cand peeled err out headed nrefrows grafts pr oid kind name c ty
  COMMITS=""; NCOMMITS=0
  head_state
  # An unborn HEAD in a repository that never held anything needs nothing
  # from the scratch directory: no floor, and no TMPDIR required.
  if [ -z "$head_commit" ] && ! repo_has_history; then return 0; fi
  scratch_dir
  cand="$scratch/cand"; peeled="$scratch/peeled"; err="$scratch/refs.err"
  COMMITS="$scratch/commits"
  : >"$cand"; : >"$COMMITS"; : >"$COMMITS.tips"
  # A graft file rewrites parent links wherever git walks history, and
  # GIT_NO_REPLACE_OBJECTS does not turn it off: it could make a commit a ref was
  # moved off look like an ancestor of what the ref names now. It is deprecated
  # (git replace --convert-graft-file), and a refusal is the safe answer.
  grafts="$(_git_clean -C "$repo" rev-parse --git-path info/grafts 2>/dev/null)" \
    || refuse "git cannot name the graft file of $(clean "$repo") — a graft file would rewrite the history the floor is read from, and the floor is not judged without knowing"
  case "$grafts" in ''|/*) ;; *) grafts="$repo/$grafts" ;; esac
  if [ -n "$grafts" ] && [ -s "$grafts" ]; then
    refuse "$(clean "$repo") has a graft file ($(clean "$grafts")), which rewrites the history the floor is read from and which git no longer supports — remove it (git replace --convert-graft-file turns it into replace refs, which are ignored here), and the floor is judged again"
  fi
  if [ -n "$head_commit" ]; then printf '%s\t%s\t%s\n' "$head_commit" tip HEAD >>"$cand"; fi
  # Every ref. git prints a warning, and leaves out of the list, a ref it
  # ignores as broken (a file that is not an object id): such a ref hides what
  # it holds, so any word on its stderr is a refusal.
  : >"$err"
  out="$(LC_ALL=C _git_clean -C "$repo" for-each-ref --format='%(objectname) %(refname)' 2>"$err")" \
    || refuse "the refs of $(clean "$repo") cannot be listed — the floor is not judged without them"
  if [ -s "$err" ]; then
    refuse "a ref of $(clean "$repo") cannot be read ($(san "$(head -n 1 "$err")")) — a ref git ignores hides what it holds, and the floor is not judged without it"
  fi
  if [ -n "$out" ]; then
    printf '%s\n' "$out" | awk '
      NF == 2 && $1 ~ /^[0-9a-f]+$/ && index($2, "refs/") == 1 {
        n = $2
        if (n ~ /^refs\/(replace|notes)\// || n == "refs/stash") next
        k = (n ~ /^refs\/heads\// || n == "refs/remotes/origin/HEAD") ? "tip" : "soft"
        printf "%s\t%s\t%s\n", $1, k, n; next }
      NF > 0 { printf "!\t!\t%s\n", $0 }' >>"$cand" \
      || refuse "the refs of $(clean "$repo") cannot be read — the floor is not judged without them"
    if grep -q '^!' "$cand"; then
      refuse "a ref of $(clean "$repo") cannot be read ($(san "$(grep -m1 '^!' "$cand" | cut -f3)")) — the floor is not judged without it"
    fi
  fi
  # The HEAD of every worktree: a linked worktree may sit on a commit no branch
  # holds.
  out="$(_git_clean -C "$repo" worktree list --porcelain 2>/dev/null)" \
    || refuse "the worktrees of $(clean "$repo") cannot be listed — the floor is not judged without them"
  printf '%s\n' "$out" | awk '
    /^worktree / { p = substr($0, 10) }
    /^HEAD / && $2 ~ /^[0-9a-f]+$/ && $2 !~ /^0+$/ { printf "%s\twt\t%s\n", $2, p }' >>"$cand" \
    || refuse "the worktrees of $(clean "$repo") cannot be read — the floor is not judged without them"
  nrefrows="$(awk -F'\t' '$3 ~ /^refs\// { n++ } END { print n + 0 }' "$cand")"
  headed=0; _git_clean -C "$repo" symbolic-ref -q HEAD >/dev/null 2>&1 || headed=1   # 1: HEAD is detached
  # Peel everything to a commit in ONE call. A line is `<commit> commit`, or
  # `<input> missing` for anything that is not (or does not reach) a commit.
  : >"$peeled"
  if [ -s "$cand" ]; then
    awk -F'\t' '{ print $1 "^{commit}" }' "$cand" \
      | _git_clean -C "$repo" cat-file --batch-check='%(objectname) %(objecttype)' >"$peeled" 2>/dev/null \
      || refuse "the refs of $(clean "$repo") cannot be peeled to commits — the floor is not judged without them"
    [ "$(wc -l <"$peeled")" -eq "$(wc -l <"$cand")" ] \
      || refuse "the refs of $(clean "$repo") cannot be peeled to commits — the floor is not judged without them"
    while IFS="$TAB" read -r pr oid kind name; do
      c="${pr%% *}"; ty="${pr#* }"
      if [ "$ty" = commit ]; then
        # another worktree's HEAD has no ref name of its own: it is named by its commit
        if [ "$kind" = wt ]; then printf '%s\t%s\n' "$c" "$c"; else printf '%s\t%s\n' "$c" "$name"; fi
        continue
      fi
      if [ "$kind" = tip ]; then
        refuse "the ref $(san "$name") does not name a commit — the floor is not judged without it"
      fi
      # A tag of a tree or a blob has no history; an object that is not there is
      # a ref that cannot be read.
      _git_clean -C "$repo" cat-file -e "$oid^{}" 2>/dev/null \
        || refuse "the ref $(san "$name") names an object $(clean "$repo") does not hold — the floor is not judged without it"
    done < <(paste -d "$TAB" "$peeled" "$cand") >"$COMMITS.tips"
    awk -F'\t' '!s[$1]++' "$COMMITS.tips" >"$COMMITS" \
      || refuse "the refs of $(clean "$repo") cannot be read — the floor is not judged without them"
  fi
  # The commits a ref or a HEAD was moved off (moved_off_commits, above).
  moved_off_commits
  NCOMMITS="$(wc -l <"$COMMITS" | tr -d ' ')"
  if [ "$NCOMMITS" -eq 0 ]; then
    # Nothing to read. Brand-new only if nothing ever happened here.
    if ! repo_has_history; then return 0; fi
    out="$(_git_clean -C "$repo" for-each-ref --count=5 --format='%(refname)' 2>/dev/null | tr '\n' ' ')" || out=""
    refuse "$(clean "$repo") has no commit a ref names, yet it has history (refs: $(san "$out"); a HEAD reflog or commit objects) — what was committed there cannot be read from here, so nothing is judged. A repository whose refs were all deleted or whose .git was replaced is not a brand-new one"
  fi
  # A detached HEAD with nothing else to read: the commit it sits on was reached
  # from somewhere no ref shows.
  if [ "$headed" -eq 1 ] && [ -n "$head_commit" ] && [ "$nrefrows" -eq 0 ] && [ "$NCOMMITS" -le 1 ]; then
    refuse "HEAD of $(clean "$repo") is detached and no ref and no reflog names anything else — the history it was detached from is not shown, and the floor is not judged without it"
  fi
}

# judge_claude_tree <.claude tree> <ref> — the committed record and gate.json of
# one `.claude` tree, judged by the same validators as the working ones, folded
# into the highest levels seen so far (head_rec_*, head_gate_*), each naming the
# first ref that held it.
judge_claude_tree() {
  local t="$1" cref="$2" m r lvl posture rf why oid
  local recs=() gates=()
  match_entries "$t" onboarding.json gate.json
  for m in ${MATCHES[@]+"${MATCHES[@]}"}; do
    case "${m%%"$TAB"*}" in
      onboarding.json) recs+=("${m#*"$TAB"}") ;;
      *) gates+=("${m#*"$TAB"}") ;;
    esac
  done
  rf="$(san "$cref")"
  for m in ${recs[@]+"${recs[@]}"}; do
    committed_blob "$m" "record .claude/onboarding.json" "$cref"
    if ! record_verdict "$BLOB"; then
      if [ "$WHY_REFUSED_CHAR" -eq 1 ]; then
        refuse "the committed record ($rf:.claude/onboarding.json) $why — the floor is not judged without it, and nothing is lowered. A record written before this rule can hold such a character; repairing the working copy is not enough while $rf holds it: re-record the choice under a tracked work item (repair chosen_by in .claude/onboarding.json, without that character) and commit it"
      fi
      refuse "the committed record ($rf:.claude/onboarding.json) $why — the floor is not judged without it; repair it under a tracked work item"
    fi
    if jq -e 'has("governance")' "$BLOB" >/dev/null 2>&1; then
      r="$(jq -r '.governance.rung' "$BLOB")"
      lvl="$(rung_level "$r")"
      if [ "$lvl" -gt "$head_rec_level" ]; then head_rec_level="$lvl"; head_rec_rung="$r"; head_rec_ref="$cref"; fi
    fi
  done
  for m in ${gates[@]+"${gates[@]}"}; do
    committed_blob "$m" ".claude/gate.json" "$cref"
    if ! posture="$(run_resolver --gate-file "$BLOB" 2>/dev/null </dev/null)"; then
      # The command offered names the blob by its object id, never by the ref:
      # a ref name is whatever was pushed (`x$(…)` is a valid one), and a
      # command the reader is told to run must hold nothing a pusher chose.
      oid="${m##* }"
      case "$oid" in ""|*[!0-9a-f]*) oid="<object id>" ;; esac
      refuse "the committed .claude/gate.json ($rf) cannot be resolved — the floor is not judged without it (run: git -C $(clean "$repo") cat-file blob $oid > <file>; bash $(clean "$RESOLVER") --gate-file <file>)"
    fi
    gate_posture "$posture" || refuse "the committed .claude/gate.json ($rf) resolves to '$(san "$gp_profile")', which the vocabulary does not hold"
    if [ "$gp_level" -gt "$head_gate_level" ]; then
      head_gate_level="$gp_level"; head_gate_rung="$gp_profile"; head_gate_ref="$cref"; head_gate_default=0
      if [ "$gp_gated" = true ] && [ "$gp_source" != declared ]; then head_gate_default=1; fi
    fi
  done
}

# read_committed — the committed record and gate.json of every commit
# committed_refs reads (HEAD, every ref, every worktree's HEAD, every commit a
# ref was moved off), judged by the same validators as the working ones. Sets
# head_rec_level/head_rec_rung/head_rec_ref and
# head_gate_level/head_gate_rung/head_gate_ref/head_gate_default (1 when the
# level is the resolver's default for a gated file without a profile).
# The cost does not grow with the number of refs: the root trees are listed in
# ONE git process and ONE jq (git diff-tree --stdin against the empty tree —
# `ls-tree` takes one tree per process), a `.claude` tree is listed once however
# many commits hold it, and nothing is passed on a command line (SR-6).
# DEFERRED: AB#1086 (CR-3 stale-branch-blocks-onboarding, CR-4 fold-only-inner-entry-refused, CR-10 refusal-names-wrong-path, R4)
read_committed() {
  local empty name mode oid exact
  head_rec_level=0; head_rec_rung=""; head_rec_ref=""
  head_gate_level=0; head_gate_rung=""; head_gate_ref=""; head_gate_default=0
  committed_refs
  [ "$NCOMMITS" -gt 0 ] || return 0
  # The root tree of every commit: `<tree> tree` on one line, or `... missing`.
  awk -F'\t' '{ print $1 "^{tree}" }' "$COMMITS" \
    | _git_clean -C "$repo" cat-file --batch-check='%(objectname) %(objecttype)' >"$scratch/roots" 2>/dev/null \
    || refuse "the committed trees of $(clean "$repo") cannot be read — the floor is not judged without them"
  [ "$(wc -l <"$scratch/roots")" -eq "$NCOMMITS" ] \
    || refuse "the committed trees of $(clean "$repo") cannot be read — the floor is not judged without them"
  # One row per DISTINCT root tree, named by the first ref that holds it.
  paste -d "$TAB" "$scratch/roots" "$COMMITS" \
    | awk -F'\t' '{ split($1, a, " "); if (a[2] != "tree") { print "!"; next } if (!s[a[1]]++) print a[1] "\t" $3 }' >"$scratch/rootrows"
  if grep -q '^!' "$scratch/rootrows"; then
    refuse "the committed trees of $(clean "$repo") cannot be read — the floor is not judged without them"
  fi
  empty="$(_git_clean -C "$repo" hash-object -t tree /dev/null 2>/dev/null)" \
    || refuse "git cannot name the empty tree of $(clean "$repo") — the floor is not judged without it"
  # Every top-level entry of every distinct root, as `<tree1> <tree2>` headers
  # and NUL-terminated raw entries (an entry that is added: against the empty
  # tree, all of them are). Submodules are never left out of it.
  awk -F'\t' -v e="$empty" '{ print e " " $1 }' "$scratch/rootrows" \
    | _git_clean -C "$repo" diff-tree -z --raw --no-abbrev --no-renames --ignore-submodules=none --stdin >"$scratch/roots.diff" 2>/dev/null \
    || refuse "the committed trees of $(clean "$repo") cannot be listed — the floor is not judged without them"
  # The entries named `.claude` (the folding of match_entries), as
  # `<root>\t<mode>\t<object>\t<1 if the name is exactly .claude>`. A token that
  # is a raw entry is followed by its name; the first one of a tree also starts
  # with the `<tree1> <tree2>` header line.
  jq -Rrs "$FOLD_JQ"'
      split("\u0000") as $t
      | foreach range(0; $t | length) as $i
          ({root: null, want: null, emit: null};
           (.emit = null)
           | if .want != null then
               .emit = [.root, .want[0], .want[1], $t[$i]] | .want = null
             else
               ([$t[$i] | capture("^(?:(?<h1>[0-9a-f]+) (?<h2>[0-9a-f]+)\n)?:(?<m1>[0-7]+) (?<m2>[0-7]+) (?<o1>[0-9a-f]+) (?<o2>[0-9a-f]+) (?<st>[A-Z]+)$")] | .[0]) as $c
               | if $c == null then .
                 else (if $c.h2 != null then .root = $c.h2 else . end) | .want = [$c.m2, $c.o2] end
             end;
           .emit)
      | select(. != null)
      | select((.[3] | ascii_fold | ascii_downcase) == ".claude")
      | "\(.[0])\t\(.[1])\t\(.[2])\t\(if .[3] == ".claude" then 1 else 0 end)"' \
      "$scratch/roots.diff" >"$scratch/claude.rows" 2>/dev/null \
    || refuse "the committed trees of $(clean "$repo") cannot be listed — the floor is not judged without them"
  # In ref order: `<ref>\t<mode>\t<object>\t<exact>` per `.claude` entry, a
  # directory only the first time its tree is met.
  awk -F'\t' '
    NR == FNR { n[$1]++; mo[$1, n[$1]] = $2; ob[$1, n[$1]] = $3; ex[$1, n[$1]] = $4; next }
    { r = $1
      for (i = 1; i <= n[r]; i++) {
        if (mo[r, i] == "040000" && seen[ob[r, i]]++) continue
        print $2 "\t" mo[r, i] "\t" ob[r, i] "\t" ex[r, i] } }' \
    "$scratch/claude.rows" "$scratch/rootrows" >"$scratch/claude.todo"
  # DEFERRED: AB#1086 (SR-12 per-tree-judging-cost-unbounded)
  while IFS="$TAB" read -r -u 3 name mode oid exact; do
    # Only a directory (mode 040000) can hold the files. A .claude committed as
    # anything else — a submodule (a gitlink, mode 160000), a symlink, a file —
    # cannot be judged, as committed_blob refuses a record or gate.json that is
    # not a regular file: a submodule's own commit could hold a floor this
    # repository's history does not show (SR-16).
    if [ "$mode" = 040000 ]; then
      judge_claude_tree "$oid" "$name"
    # A name that matches only after folding case is another file on a
    # case-sensitive filesystem (an unrelated .CLAUDE), and .claude on a
    # folding one (CR-35). Exactly `.claude` is refused wherever it is.
    elif [ "$exact" = 1 ] || fs_folds_case; then
      refuse "the committed .claude ($(san "$name")) is not a directory (mode $(san "$mode")) — a submodule, symlink or file there cannot be judged, and the floor is not judged without it"
    fi
  done 3<"$scratch/claude.todo"
}

# judge — the floor: the highest of the working record, the working gate.json,
# the committed record and the committed gate.json (each the highest over HEAD,
# the local branches and the remote default branch). On a tie the first named
# here is the one the refusal names.
judge() {
  read_record
  read_posture
  read_committed
  floor_level=0; floor_why=""; floor_kind=""; stale_note=""; floor_ref_name=""
  if [ -n "$recorded" ]; then
    floor_level="$rec_level"; floor_kind=record
    floor_why="the recorded rung '$recorded' (chosen by $(san "$recorded_by") at $recorded_at)"
  fi
  if [ "$eff_level" -gt "$floor_level" ]; then
    floor_level="$eff_level"
    if [ -n "$declared_rung" ]; then
      floor_kind=declared; floor_why="the rung '$declared_rung' that .claude/gate.json declares"
    else
      floor_kind=default; floor_why="the most-governed default '$eff_rung' that .claude/gate.json resolves to"
    fi
    if [ -n "$recorded" ]; then
      stale_note="The record is stale: it says '$recorded' (R$rec_level), but .claude/gate.json holds the repository at R$eff_level — a change that did not update the record."
    fi
  fi
  if [ "$head_rec_level" -gt "$floor_level" ]; then
    floor_level="$head_rec_level"; floor_kind="head"; floor_ref_name="$head_rec_ref"
    floor_why="the rung '$head_rec_rung' that the committed record ($(san "$head_rec_ref"):.claude/onboarding.json) holds"
  fi
  if [ "$head_gate_level" -gt "$floor_level" ]; then
    floor_level="$head_gate_level"; floor_kind="head"; floor_ref_name="$head_gate_ref"
    if [ "$head_gate_default" -eq 1 ]; then
      floor_why="the most-governed default '$head_gate_rung' that the committed .claude/gate.json ($(san "$head_gate_ref")) resolves to"
    else
      floor_why="the rung '$head_gate_rung' that the committed .claude/gate.json ($(san "$head_gate_ref")) declares"
    fi
  fi
}

LOWERING_RULE="Lowering a rung is not reached through onboarding: it is a tracked work item that edits the self-protected .claude/gate.json (and removes this record) under review — see docs/governance-profile.md § Demotion and promotion. The declared posture and this record stay unchanged until it lands."

# DEFERRED: AB#1086 (R10 refusal-lacks-clearing-hint)
# decide — the refusal `check` and `set-rung` share, before any "unchanged"
# exit: a rung below the floor (exit 3).
decide() {
  [ "$want_level" -lt "$floor_level" ] || return 0
  if [ "$floor_kind" = default ]; then
    say "refused: effective '$eff_rung' (R$eff_level, by default) -> chosen '$rung' (R$want_level). .claude/gate.json declares protected paths but no governance profile, so the resolver enforces its most-governed default, '$eff_rung', today; choosing '$rung' lowers what is enforced, and a default is not a choice anybody can be shown to have made."
  else
    say "refused: '$rung' (R$want_level) is lower than $floor_why (R$floor_level)."
  fi
  [ -z "$stale_note" ] || say "$stale_note"
  if [ "$floor_kind" = head ]; then
    say "The floor follows what is committed — at HEAD, on every ref (branches, remote-tracking branches, tags), in every worktree's HEAD and in the commits a ref was moved off (the reflogs) — and the ref or commit named above set it. Moving HEAD or a branch, or an uncommitted deletion or edit of the record or of .claude/gate.json, lowers nothing, and neither does deleting a branch while a ref or a HEAD reflog still holds the commit. A HEAD reflog holds a commit only until some ref or a HEAD (any worktree) reaches a commit descending from it: a stash is a commit, so a stash, a detach onto it and the branch deleted lets the floor fall, and that is a lowering made by a commit. Only a lowering committed on all of those, made under the rule below, lowers it."
    case "$floor_ref_name" in
      *[!0-9a-f]*|"") ;;
      *) say "That commit is named by its own id because no ref holds it: it is another worktree's HEAD, or one that a ref or HEAD was moved off (see git reflog)." ;;
    esac
  fi
  say "$LOWERING_RULE"
  exit 3
}

# chooser — the target repository's git user.name, without the characters a
# record may not hold, trimmed, and cut to 128 characters; empty when nothing
# is left of it. A failure (status 1) is the text rules failing, never "no name":
# call it through pick_chooser.
chooser() {
  local raw
  raw="$(_git_clean -C "$repo" config user.name 2>/dev/null || true)"
  printf '%s' "$raw" | _rec_jq -Rrs "$JQ_DEFS"' rec_chooser'
}

# pick_chooser — chooser's answer in CHOSEN; a fault of the text rules refuses
# (exit 1), where set -e would otherwise leave jq's own status (3 for a compile
# error: the "would lower the rung" code) or an empty name ("no git user.name").
CHOSEN=""
pick_chooser() { CHOSEN="$(chooser)" || refuse "$TEXT_RULES_FAULT"; }

NO_CHOOSER="has no git user.name with a visible character in it — the record must name who chose the rung; set it (git config user.name) and choose again"

# lock_mtime <dir> — its modification time in epoch seconds, or empty. GNU stat
# first: BSD stat rejects -c loudly, but GNU stat ACCEPTS -f %m and "succeeds"
# with non-epoch text, so the answer is checked to be a number either way (the
# approach of scripts/boards/mock.sh's _mock_mtime).
lock_mtime() {
  local m
  m="$(stat -c %Y "$1" 2>/dev/null)" || m="$(stat -f %m "$1" 2>/dev/null)" || m=""
  case "$m" in ''|*[!0-9]*) m="" ;; esac
  printf '%s' "$m"
}

# A lock with no PID — an empty directory, or one with an empty PID file — is a
# holder that is taking the lock this instant (its PID follows the mkdir at
# once) or one killed before it got that far. Older than this many seconds it is
# taken for the second; a run that was only stopped that long then finds its PID
# is not in the lock at the name (claim_lock).
LOCK_EMPTY_STALE_SECONDS=2

# return_lock <aside> — give a moved-aside lock its name back with one
# rename(2), through perl as scripts/install.sh does (atomic_rename). Not `mv`:
# `mv` moves INTO a directory that is already there, so a lock another run had
# taken meanwhile got the moved one nested inside it, and every later run
# refused it (CR-32). rename(2) fails where the name holds anything but an empty
# directory. An empty one is replaced: a run that has not written its PID yet
# then finds one that is not its own (claim_lock) and waits, and a holder that
# is releasing has its rmdir fail, which it ignores. Returns 0 only when <aside> is
# gone: with no perl, or one that fails or does nothing, it is still there and
# the caller removes it.
return_lock() {
  perl -e 'rename($ARGV[0], $ARGV[1]) or exit 1' "$1" "$lock" </dev/null >/dev/null 2>&1 || true
  [ ! -e "$1" ] && [ ! -L "$1" ]
}

# settle_aside — for the signal traps: a signal that lands while this run has a
# lock moved aside gives it back as it was, or removes it where the name has
# been taken, so the run leaves no moved-aside lock behind (R38). One already
# judged stale (aside_stale) is only removed: its PID file may be gone, and an
# empty lock must not be put back under the name. No command substitution, for
# the reason read_pid gives.
settle_aside() {
  [ -d "$aside" ] || return 0
  if [ "$aside_stale" -eq 0 ] && return_lock "$aside"; then return 0; fi
  rm -f "$aside/pid" 2>/dev/null || true
  rmdir "$aside" 2>/dev/null || true
}

# sweep_asides — remove what runs that are gone left moved aside. A run killed
# outright (SIGKILL) while it was breaking a lock runs no trap (R38). The
# directory's name holds that run's PID; once there is no such process, nothing
# else will look at it again. So it is removed even where the PID inside is a
# live holder's, which then refuses. Only a real directory of that name is
# touched, and of it only the PID file and then the directory, if that left it
# empty.
sweep_asides() {
  local d owner msg
  for d in "$lock".stale.*; do
    { [ -d "$d" ] && [ ! -L "$d" ]; } || continue
    owner="${d#"$lock".stale.}"
    [[ "$owner" =~ ^([1-9][0-9]{0,9})\.[0-9]+$ ]] || continue
    msg="$(LC_ALL=C kill -0 "${BASH_REMATCH[1]}" 2>&1 || true)"
    [[ "$msg" == *"No such process"* ]] || continue
    rm -f "$d/pid" 2>/dev/null || true
    rmdir "$d" 2>/dev/null || true
  done
}

# break_stale_lock <pid-seen> <why> — take a stale lock out of the way. It is
# MOVED aside first, to a name only this process uses: one rename(2), so of
# several waiters that judged the same lock stale exactly one moves it and the
# others find nothing to move (CR-25; scripts/boards/mock.sh
# _mock_break_stale_lock takes the same approach). What was moved is then
# checked again: it is removed only if it still holds what was judged stale
# (<pid-seen>, or nothing for a lock with no PID). If another waiter broke the
# stale lock and took a new one between this one's look and its move, a newer
# lock was moved: it is given back at once when its holder is alive and the lock
# name holds nothing but, at most, an empty directory (return_lock), and
# otherwise removed. Its holder waits out a moment with no lock name (lock_kept),
# but refuses where it finds another run's directory at the name, even a
# still-empty one its own lock is about to replace. Before it renames the record
# it checks that the record and gate.json are the ones it judged, so a record
# another run wrote while the lock was away stands, and then that the lock still
# holds its PID; its cleanup removes the lock only when it reads its own PID
# there. These are checks, not holds: a move or a write that lands between a
# check and the step it guards (the rename of the record; the removal of the
# lock) is not seen (unenforced). Returns 0 when it removed a stale lock, 1 otherwise. `aside` and
# `aside_stale` are global for the signal traps.
# DEFERRED: AB#1084 (CR-37 duplicated-lock-helper)
# DEFERRED: AB#1169 (R-3 doc-drift, R-4 unasserted-staging)
break_stale_lock() {
  local seen="$1" why="$2" now
  aside_stale=0
  aside="$lock.stale.$$.${RANDOM}"
  mv "$lock" "$aside" 2>/dev/null || return 1
  read_pid "$aside"
  now="$PID_READ"
  if [ "$now" = "$seen" ]; then
    aside_stale=1
    rm -f "$aside/pid" 2>/dev/null || true
    rmdir "$aside" 2>/dev/null \
      || refuse "moved a stale lock aside to $(clean "$aside") but cannot remove it — nothing was recorded; check it and remove it"
    say "broke a stale lock: $why"
    return 0
  fi
  # A newer lock was moved. Give it back while its holder is alive (or has not
  # written its PID yet). Otherwise it is nobody's any more: a holder that is
  # gone left it, the name has been taken by a third run, or perl could not
  # rename it; its holder, if alive, finds its PID gone from the lock and
  # refuses before it renames anything. So it is removed rather than left lying
  # about.
  local alive=1 msg
  if [ -n "$now" ]; then
    msg=""
    if [[ "$now" =~ ^[1-9][0-9]{0,9}$ ]]; then msg="$(LC_ALL=C kill -0 "$now" 2>&1 || true)"; else alive=0; fi
    if [[ "$msg" == *"No such process"* ]]; then alive=0; fi
  fi
  if [ "$alive" -eq 1 ] && return_lock "$aside"; then
    return 1
  fi
  rm -f "$aside/pid" 2>/dev/null || true
  rmdir "$aside" 2>/dev/null \
    || refuse "moved a lock aside to $(clean "$aside") while breaking a stale one and cannot remove it — nothing was recorded; check it and remove it"
  return 1
}

# read_pid <lock dir> — set PID_READ from <dir>/pid. Only a plain file that is
# no link is opened (a FIFO would hang the run, and a link would read a file
# from outside the lock), and at most 32 characters of it are read, fewer than
# that making a PID file: PID_READ is then its first line. It is "?" for a `pid`
# this script does not write (a link, not a plain file, 32 characters or more),
# and empty when there is none or it cannot be read. The look at the file's type
# and its open are two steps (unenforced).
# Builtins only: it also runs from the signal trap's cleanup, where a command
# substitution is not to be relied on.
PID_READ=""
read_pid() {
  local f="$1/pid" raw=""
  PID_READ=""
  # Each test is true of what is there; a file removed meanwhile fails them all.
  if [ -L "$f" ] || [ -d "$f" ] || [ -p "$f" ] || [ -S "$f" ] || [ -b "$f" ] || [ -c "$f" ]; then
    PID_READ="?"
    return 0
  fi
  [ -f "$f" ] || return 0
  { IFS= read -r -d '' -n 32 raw <"$f"; } 2>/dev/null || true
  if [ "${#raw}" -ge 32 ]; then PID_READ="?"; else PID_READ="${raw%%$'\n'*}"; fi
}

# claim_lock — after this process's mkdir of the lock: write its PID, which is
# the claim. The file is created only if absent (noclobber: O_CREAT|O_EXCL), so
# where two runs each believe they made the directory — one of them after a
# waiter moved the first aside and put it back — only one writes it, as with
# scripts/boards/mock.sh's claim file. The write can land in a file that is no
# longer in the lock: a run stopped between creating and writing it for longer
# than LOCK_EMPTY_STALE_SECONDS has its lock broken. So the claim holds only
# when the lock that carries the name is read to hold this PID (lock_kept).
# `locked` says a claim was written, so that cleanup releases it, and
# acquire_lock takes it up, if it is at the name after all.
claim_lock() {
  local _
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    if ( set -C; printf '%s\n' "$$" >"$lock/pid" ) 2>/dev/null; then
      locked=1
      lock_kept && return 0
      return 1
    fi
    { [ -e "$lock/pid" ] || [ -L "$lock/pid" ]; } && return 1   # another run's claim
    sleep 0.05
  done
  return 1
}

# lock_still_held — the lock directory holds this process's PID.
lock_still_held() {
  [ "$locked" -eq 1 ] || return 1
  read_pid "$lock"
  [ "$PID_READ" = "$$" ]
}

# lock_kept — lock_still_held, waiting out a moment in which the lock name is
# free: a waiter that moved this live lock aside by mistake puts it back at
# once (break_stale_lock). A lock name another run has taken is an answer.
lock_kept() {
  local _
  for _ in 1 2 3 4 5 6 7 8 9 10; do
    lock_still_held && return 0
    { [ -e "$lock" ] || [ -L "$lock" ]; } && return 1
    sleep 0.05
  done
  return 1
}

# acquire_lock — the lock directory, holding this process's PID. A lock whose
# PID names no running process (a run killed outright), or one with no PID older
# than LOCK_EMPTY_STALE_SECONDS (a run killed between mkdir and writing its
# PID), is broken; a lock directory holding anything else, or a `pid` that is not
# a PID file (read_pid), is not this script's and is refused. What a killed run
# left moved aside is removed first.
acquire_lock() {
  local tries n=0 entries pid msg stale mt age
  lock="$claude/.onboarding.json.lock"
  tries="${ONBOARD_RECORD_LOCK_TRIES:-50}"
  [[ "$tries" =~ ^[1-9][0-9]{0,2}$ ]] || tries=50
  sweep_asides
  while :; do
    if mkdir "$lock" 2>/dev/null && claim_lock; then return 0; fi
    # A holder can release the lock at any point of this look: each test is true
    # of what is there, and a listing that fails is not the end of the run.
    if [ -L "$lock" ] || [ -f "$lock" ] || [ -p "$lock" ] || [ -S "$lock" ] || [ -b "$lock" ] || [ -c "$lock" ]; then
      refuse "$(clean "$lock") exists and is not a lock directory — nothing was recorded. Remove it (not the record) once you have checked what it is, and choose again"
    fi
    # (Gone again already — released, or moved aside by another waiter — and
    # the next round's mkdir decides; every round counts towards the limit.)
    entries="$(find "$lock" -mindepth 1 -maxdepth 1 -print 2>/dev/null | sed 's#^.*/##' | LC_ALL=C sort | tr '\n' ' ')" \
      || entries="?"  # not listed: gone, or unreadable; no listed name reads so
    case "$entries" in
      ''|'pid '|'?') ;;
      *) refuse "$(clean "$lock") holds files this script never writes ($(san "$entries")) — it is not a lock an onboarding made; nothing was recorded. Check it, remove that directory (not the record), and choose again" ;;
    esac
    read_pid "$lock"
    pid="$PID_READ"
    # This run's claim, at the name after claim_lock had given up on it.
    if [ "$locked" -eq 1 ] && [ "$pid" = "$$" ]; then return 0; fi
    if [ "$pid" = "?" ]; then
      refuse "$(clean "$lock")/pid is not a PID file this script writes (a link, not a plain file, or too long) — it is not a lock an onboarding made; nothing was recorded. Check it, remove that directory (not the record), and choose again"
    fi
    stale=""
    if [ ! -d "$lock" ]; then
      :
    elif [ -n "$pid" ]; then
      # `kill -0` fails for a process that is gone ("No such process") and for
      # one this process may not signal ("Operation not permitted" — another
      # user's, or outside a sandbox): only the first is a dead holder.
      msg=""
      if [[ "$pid" =~ ^[1-9][0-9]{0,9}$ ]]; then msg="$(LC_ALL=C kill -0 "$pid" 2>&1 || true)"; fi
      if [[ "$msg" == *"No such process"* ]]; then
        stale="left by process $pid, which is no longer running"
      fi
    elif [ -z "$entries" ] || { [ -f "$lock/pid" ] && [ ! -L "$lock/pid" ] && [ ! -s "$lock/pid" ]; }; then
      mt="$(lock_mtime "$lock")"
      if [ -n "$mt" ]; then
        age=$(( $(date +%s) - mt ))
        if [ "$age" -gt "$LOCK_EMPTY_STALE_SECONDS" ]; then
          stale="a lock with no PID, ${age}s old, left by a run killed before it wrote its PID"
        fi
      fi
    fi
    if [ -n "$stale" ] && break_stale_lock "$pid" "$stale"; then continue; fi
    n=$((n + 1))
    if [ "$n" -ge "$tries" ]; then
      refuse "another onboarding holds $(clean "$lock")${pid:+ (process $(san "$pid"))} — nothing was recorded. If none is running, remove that directory (not the record) and choose again"
    fi
    sleep 0.1
  done
}

# judged_files — the bytes of the record and of gate.json as they stand, one
# line each (`-` for none), for set-rung to tell that neither changed between
# its judging and its rename.
judged_files() {
  local f
  for f in "$record" "$claude/gate.json"; do
    if [ -f "$f" ] && [ ! -L "$f" ]; then cksum <"$f" || return 1; else echo -; fi
  done
}

# ---------------------------------------------------------------------------
# CLI
# ---------------------------------------------------------------------------
[ "$#" -ge 1 ] || usage_error "usage: record.sh check|set-rung|show|validate|protects|rungs [options] (see --help)"
cmd="$1"; shift
case "$cmd" in
  -h|--help)
    # From "Usage:" to the end of the header comment, the whole Exit paragraph
    # included.
    awk '/^# Usage:/ { f = 1 } f && !/^#/ { exit } f' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
    exit 0 ;;
  check|set-rung|show|validate|protects|rungs) ;;
  *) usage_error "unknown command: $(san "$cmd")" ;;
esac

repo=""; rung=""; gate_file=""
files=()
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo) [ "$#" -ge 2 ] || usage_error "--repo needs a directory"; repo="$2"; shift 2 ;;
    --rung) [ "$#" -ge 2 ] || usage_error "--rung needs a rung"; rung="$2"; shift 2 ;;
    --file)
      [ "$#" -ge 2 ] || usage_error "--file needs a path"
      # Refused, not rewritten: a path that starts with '-' is read as an option
      # or as stdin by some of the readers below and as a file by the others, so
      # one --file would be two sources. (A file of that name: --file ./<path>.)
      case "$2" in
        -*) usage_error "--file takes a path that does not start with '-' — refused: $(san "$2"); write ./<path> for a file of that name ('-' is not read as stdin)" ;;
      esac
      files+=("$2"); shift 2 ;;
    --gate-file) [ "$#" -ge 2 ] || usage_error "--gate-file needs a path"; gate_file="$2"; shift 2 ;;
    *) usage_error "unknown option: $(san "$1")" ;;
  esac
done
nfiles="${#files[@]}"

case "$cmd" in
  protects)
    { [ -z "$repo" ] && [ -z "$rung" ] && [ "$nfiles" -eq 0 ]; } \
      || usage_error "protects takes only --gate-file"
    [ -n "$gate_file" ] || usage_error "protects needs --gate-file <path>"
    [ ! -L "$gate_file" ] || refuse "$(clean "$gate_file") is a symlink — a declaration is never read through one; cannot judge whether it protects '$RECORD_REL'"
    [ -f "$gate_file" ] || refuse "$(clean "$gate_file") is not a file"
    # Asked of the edit gate itself, with no marker, in a scratch repository
    # holding a copy of the file: ONLY its `deny protected-no-marker` means the
    # record is protected. Any other answer — a gate.json it cannot understand,
    # a path it cannot resolve, a crash — is no answer either way.
    prc=0
    scratch_dir
    dry_home
    if ! sr="$(scratch_repo protects "$gate_file")"; then
      refuse "cannot build a scratch repository — cannot judge whether $(clean "$gate_file") protects '$RECORD_REL'"
    fi
    edit_gate_verdict "$sr" "$DRY_HOME" "record.sh protects" || prc=$?
    case "$prc" in
      1) exit 0 ;;
      0) refuse "$(clean "$gate_file") declares no protected pattern covering '$RECORD_REL'" ;;
      *) refuse "$gate_why — cannot judge whether $(clean "$gate_file") protects '$RECORD_REL'" ;;
    esac ;;
esac
[ -z "$gate_file" ] || usage_error "--gate-file belongs to protects"

load_vocabulary

case "$cmd" in
  rungs)
    { [ -z "$repo" ] && [ -z "$rung" ] && [ "$nfiles" -eq 0 ]; } || usage_error "rungs takes no options"
    rung_vocabulary | sed "s/$TAB/${TAB}R/"
    exit 0 ;;
  validate)
    [ -z "$rung" ] || usage_error "validate takes no --rung"
    if [ -n "$repo" ] && [ "$nfiles" -gt 0 ]; then usage_error "--repo and --file are mutually exclusive"; fi
    if [ "$nfiles" -eq 0 ]; then
      [ -n "$repo" ] || usage_error "validate needs --repo <dir> or --file <path>"
      resolve_repo
      files=("$record")
      # No record at all (not even a dangling symlink) is a repository that has
      # not decided, not a malformed file.
      if [ ! -e "$record" ] && [ ! -L "$record" ]; then
        say "$(clean "$record") does not exist — the repository is undecided (see show)"
        exit 1
      fi
    fi
    vrc=0
    for f in "${files[@]}"; do
      if ! record_verdict "$f"; then
        say "$(clean "$f") $why"
        vrc=1
      fi
    done
    exit "$vrc" ;;
esac

# check, show and set-rung all act on a repository.
[ "$nfiles" -eq 0 ] || usage_error "$cmd takes --repo, not --file"
[ -n "$repo" ] || usage_error "$cmd needs --repo <dir>"

if [ "$cmd" = show ]; then
  [ -z "$rung" ] || usage_error "show takes no --rung"
  resolve_repo
  read_record
  WANT_DIALS=1
  read_posture
  jq -n -c --arg dprofile "$dials_profile" --arg dsource "$dials_source" --argjson dials "$dials_json" --argjson deviations "$deviations_json" --argjson warnings "$warnings_json" --arg file "$(clean "$record")" --argjson present "$([ "$existing" -eq 1 ] && echo true || echo false)" \
        --arg rung "$recorded" --arg by "$recorded_by" --arg at "$recorded_at" \
        --arg rel "$harness_rel" --argjson gate "$([ "$gate_present" -eq 1 ] && echo true || echo false)" \
        --argjson gated "$gated" --arg declared "$declared_rung" --arg eff "$eff_rung" \
        --arg efflevel "R$eff_level" --arg source "$posture_source" '
    (if $rung == "" then {status: "undecided"} else {status: "recorded"} end)
    + {file: $file, present: $present}
    + (if $rung == "" then {} else {rung: $rung, chosen_by: $by, chosen_at: $at} end)
    + (if $present then {harness_release: $rel} else {} end)
    + {posture: {gate_json: $gate, gated: $gated,
                 declared_rung: (if $declared == "" then null else $declared end),
                 effective_rung: $eff, effective_level: $efflevel, source: $source,
                 profile: $dprofile, profile_source: $dsource,
                 dials: $dials, deviations: $deviations, warnings: $warnings},
       consistent: (if $rung == "" then null else ($rung == $declared) end)}'
  exit 0
fi

# ---- check / set-rung -----------------------------------------------------
[ -n "$rung" ] || usage_error "$cmd needs --rung <$(rung_list_text | sed 's/, /|/g')>"
if ! want_level="$(rung_level "$rung")"; then
  refuse "'$(san "$rung")' is not a rung — choose one of: $(rung_list_text)"
fi

resolve_repo
need_hook_lib
marker="$claude/wi-context.json"
if [ -L "$marker" ]; then
  refuse "$(clean "$marker") is a symlink — a work-item marker is never read through one; nothing was judged"
fi

if [ "$cmd" = check ]; then
  judge
  decide
  if [ "$rung" = "$recorded" ] && [ "$declared_rung" = "$rung" ]; then
    printf "onboarding: rung '%s' is already recorded (chosen by %s at %s) and declared — unchanged; nothing to declare or record\n" \
      "$rung" "$(san "$recorded_by")" "$recorded_at"
    exit 0
  fi
  [ -z "$stale_note" ] || say "$stale_note"
  # What set-rung would refuse after the declaration has been written.
  if [ "$rung" != "$recorded" ]; then
    pick_chooser
    [ -n "$CHOSEN" ] || refuse "set-rung would be refused: $(clean "$repo") $NO_CHOOSER — declare nothing until it is set"
    dry_home
    vrc=0
    if [ "$declared_rung" = "$rung" ]; then
      # Already declared: the record's write is judged as set-rung's will be,
      # on this repository (a dry run: logged nowhere; dry_home says what
      # differs) — its toplevel in the environment set-rung's run will have
      # (the real HOME).
      edit_gate_verdict "$repo" "$DRY_HOME" "record.sh check" "$REAL_HOME" || vrc=$?
    else
      # Not declared yet, so not `ungated`: a repository not already on
      # ungated has a floor above it and decide has refused (exit 3). Still to
      # be declared, and the declaration protects the record (the template
      # does; § 2 adds it to an existing gate.json): judged by the edit gate in
      # a scratch repository holding such a declaration and a copy of this
      # repository's marker.
      [ "$rung" != "$UNGATED" ] || refuse "internal: '$UNGATED' is not declared here, yet no floor refused it — nothing was judged"
      printf '%s' '{"protected":[".claude/gate.json",".claude/onboarding.json"]}' >"$scratch/protecting-gate.json"
      # What set-rung's run will need on this repository, in the environment it
      # will run in (the real HOME): the scratch repository stands in for the
      # gate's verdict only.
      gate_preconditions "$repo" "$REAL_HOME" || vrc=2
      sr=""
      if [ -f "$marker" ]; then sr="$(scratch_repo check "$scratch/protecting-gate.json" "$marker")" || sr=""
      else sr="$(scratch_repo check "$scratch/protecting-gate.json")" || sr=""; fi
      if [ "$vrc" -ne 0 ]; then
        :  # the precondition above said why (gate_why)
      elif [ -z "$sr" ]; then
        gate_why="cannot build a scratch repository"; vrc=2
      else
        edit_gate_verdict "$sr" "$DRY_HOME" "record.sh check" || vrc=$?
      fi
    fi
    case "$vrc" in
      0) ;;
      3) refuse "set-rung would be refused: the edit gate says: $gate_why — declare nothing until that is resolved" ;;
      1) refuse "set-rung would be refused once the declaration protects $RECORD_REL: the edit gate says: $gate_why Write the marker of the onboarding's work item (.claude/wi-context.json) first — declare nothing until then" ;;
      *) refuse "set-rung would be refused: $gate_why — declare nothing until it can be judged" ;;
    esac
  fi
  if [ "$rung" = "$UNGATED" ] && [ "$gate_present" -eq 0 ]; then
    printf "onboarding: '%s' may be chosen — write no .claude/gate.json, then record it: record.sh set-rung --repo %s --rung %s\n" \
      "$rung" "$(clean "$repo")" "$rung"
  elif [ "$rung" = "$UNGATED" ]; then
    printf "onboarding: '%s' may be chosen — it is already declared: .claude/gate.json declares no protected path; record it with set-rung: record.sh set-rung --repo %s --rung %s\n" \
      "$rung" "$(clean "$repo")" "$rung"
  elif [ "$declared_rung" = "$rung" ]; then
    printf "onboarding: '%s' may be chosen — it is already declared in .claude/gate.json; record it with set-rung: record.sh set-rung --repo %s --rung %s\n" \
      "$rung" "$(clean "$repo")" "$rung"
  else
    printf "onboarding: '%s' may be chosen — declare it in .claude/gate.json (protecting %s), then record it: record.sh set-rung --repo %s --rung %s\n" \
      "$rung" "$RECORD_REL" "$(clean "$repo")" "$rung"
  fi
  exit 0
fi

# ---- set-rung: under the lock, from here to the rename ---------------------
# The lock is a directory (mkdir is atomic everywhere), taken before the record
# is read and released after it is renamed into place. A waiter can move a live
# lock aside by mistake (break_stale_lock), and another run can then record
# meanwhile; so what was judged is noted here and compared again before the
# rename, and two onboardings do not both pass the floor on the same old record
# and the last rename win — except where the other run's move or write lands
# after those checks and before the rename (unenforced).
if [ ! -d "$claude" ]; then
  mkdir "$claude" || refuse "cannot create $(clean "$claude")"
  created_claude=1
fi
acquire_lock
judged="$(judged_files)" || refuse "cannot read $(clean "$record") and .claude/gate.json to note what is judged — nothing was recorded"

judge
decide

# The record never runs ahead of the declaration.
if [ "$declared_rung" != "$rung" ]; then
  if [ "$gate_present" -eq 0 ]; then
    refuse "refused: no .claude/gate.json declares '$rung' yet — declare the posture first (check, declare, then record); a record is never written ahead of the declaration"
  fi
  if [ "$gated" != true ]; then
    refuse "refused: .claude/gate.json declares no protected path, so the edit gate is off and the repository is ungated (R0) whatever its governance key says — not '$rung'. Declare the posture first (check, declare, then record); a record is never written ahead of the declaration"
  fi
  refuse "refused: .claude/gate.json declares '${declared_rung:-no governance profile}', not '$rung' — declare the posture first (check, declare, then record); a record is never written ahead of the declaration"
fi

if [ "$rung" = "$recorded" ]; then
  printf "onboarding: rung '%s' is already recorded (chosen by %s at %s) — unchanged\n" \
    "$rung" "$(san "$recorded_by")" "$recorded_at"
  exit 0
fi

pick_chooser
chosen_by="$CHOSEN"
[ -n "$chosen_by" ] || refuse "$(clean "$repo") $NO_CHOOSER"

# Whether the record may be written is the edit gate's answer (see the header):
# a refusal is logged by the gate, as any denied edit is.
vrc=0; edit_gate_verdict "$repo" "$REAL_HOME" "record.sh set-rung" || vrc=$?
case "$vrc" in
  0) ;;
  1) refuse "refused by the edit gate: $gate_why. Record the rung as part of the tracked edit that declares it, under its work-item marker (.claude/wi-context.json); nothing was recorded" ;;
  3) refuse "refused by the edit gate: $gate_why; nothing was recorded" ;;
  *) refuse "refused: $gate_why, so whether the record may be written is unknown; nothing was recorded" ;;
esac

chosen_at="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
release="$(harness_release)"
legacy='[]'
if [ "$existing" -eq 1 ]; then legacy="$(jq -c '.legacy' "$record")"; fi

# Written beside the record and renamed over it: one rename(2) in one directory,
# so an interrupted write leaves the old record or the new one, never a torn one.
tmp="$(mktemp "$claude/.onboarding.json.XXXXXX")" || refuse "mktemp in $(clean "$claude") failed — nothing was recorded"
jq -n --arg schema "$RECORD_SCHEMA" --arg release "$release" --arg rung "$rung" \
      --arg by "$chosen_by" --arg at "$chosen_at" --argjson legacy "$legacy" \
  '{schema: $schema, harness_release: $release,
    governance: {rung: $rung, chosen_by: $by, chosen_at: $at},
    legacy: $legacy}' >"$tmp"
# The record this script writes passes the predicate it holds others to.
if ! record_verdict "$tmp"; then
  refuse "internal: the record about to be written $why — nothing was recorded"
fi
chmod 644 "$tmp"
# DEFERRED: AB#1084 (SR-10, CR-8)
# DEFERRED: AB#1084 (R8, CR-2, CR-3)

# Evidence BEFORE effect: every record written is in the gate's evidence log,
# and the work item it was written under. The entry is written and read back
# (hook_log_event_checked) before the rename; a log that cannot take it means
# no record. (The gate's own decisions are never held up by its log — this is
# the record's rule, not the gate's: a record is a grant, and a grant that
# leaves no trace is the thing the log is there to rule out.)
wi_id=""
if [ -f "$marker" ]; then
  wi_id="$(jq -rn 'input | if type == "object" and (.id? | type == "string") then .id else "" end' "$marker" 2>/dev/null || true)"
fi
hook_log_event_checked context onboard-record "$repo" "$RECORD_REL" \
  "onboarding record written by record.sh set-rung: rung '$rung' (was '${recorded:-undecided}'), chosen_by '$chosen_by'; work item: $(san "${wi_id:-none}")" \
  "record.sh set-rung" \
  || refuse "the evidence log ($(clean "$REAL_HOME")/.claude/gate-log.jsonl) cannot take the entry for this record — nothing was recorded"

# What was judged, then the lock, are checked last — after the entry, the lock
# immediately before the rename — so nothing slow sits between those checks and
# the rename that needs them.
[ "$(judged_files)" = "$judged" ] || refuse "$(clean "$record") or .claude/gate.json changed while this run held the lock — nothing was recorded (its evidence entry was already written); choose again"
lock_kept || refuse "the lock $(clean "$lock") was taken over while this run held it — nothing was recorded (its evidence entry was already written); choose again"
mv -f "$tmp" "$record" || refuse "cannot write $(clean "$record") — nothing was recorded (its evidence entry was already written)"
tmp=""

if [ -n "$recorded" ]; then
  printf "onboarding: rung '%s' recorded (was '%s'), chosen by %s at %s, in %s\n" \
    "$rung" "$recorded" "$chosen_by" "$chosen_at" "$(clean "$record")"
else
  printf "onboarding: rung '%s' recorded, chosen by %s at %s, in %s\n" \
    "$rung" "$chosen_by" "$chosen_at" "$(clean "$record")"
fi
