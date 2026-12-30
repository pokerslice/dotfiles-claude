# tests/harness/gate-hooks-helpers.bash — shared setup, teardown, fixtures and
# hook drivers for the gate-hooks*.bats files (split by requirement, AB#793).
# Loaded with `load gate-hooks-helpers`; defines no tests.
#
# Every definition below moved here unchanged from tests/harness/gate-hooks.bats,
# except the cost-bound drivers (_cpu_run, _timed_hook and what they share),
# which measure CPU time behind a hang guard since AB#881, and the input
# encoders guard() and gate_json() now share with them (guard_input,
# gate_input), and _harness_fixture's seed, which carries the external-skills
# allowlist since AB#664, and its projection step, which lays the legacy
# checkout layout down directly since AB#1037 (WHICH LAYOUT, below).
# gate-hooks-drivers.bats tests the drivers themselves.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"

# CPU-time measurement (cpu_ms) for the cost bounds the drivers below carry.
load '../lib/cpu-time'
# fixture_installer_env: the fixture below runs the installer's projection step.
load '../lib/fixture-repo'

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/gate-hooks-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  fixture_installer_env
  WORK="$(mktemp -d "${TMPDIR:-/tmp}/gate-hooks-work.XXXXXX")"; WORK="$(cd -P "$WORK" && pwd)"
  # The override is an environment knob; a leaked one would silently turn every
  # denial assertion into a vacuous pass. RUNNER_ID is the same shape of hazard
  # for the one-writer tests below: inherited from the invoking shell it could
  # match (or fail to match) a fixture marker by accident.
  unset CLAUDE_GATE_OVERRIDE
  unset RUNNER_ID
  # The hook now resolves the actor from stable sources (AB#602): RUNNER_ID,
  # else CLAUDE_SESSION_ID, else ${CLAUDE_CONFIG_DIR:-$HOME/.claude}/runner-id.
  # Neutralize the latter two the same way, so a leaked session id or a real
  # ~/.claude/runner-id can't accidentally match/mismatch a fixture marker.
  unset CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR
  # Hermetic git: the guard resolves the default branch from config, and this
  # machine's SYSTEM gitconfig (Xcode ships one setting init.defaultBranch=main)
  # is not neutralized by HOME alone. Without this the fixtures assert against
  # whatever the developer's toolchain happens to declare.
  # (GIT_CONFIG_SYSTEM is not enough — Apple git ignores it; NOSYSTEM is honored
  # by every git version in play.)
  export GIT_CONFIG_GLOBAL="$FAKE_HOME/absent.gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
  LOG="$FAKE_HOME/.claude/gate-log.jsonl"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && fixture_rm_rf "$FAKE_HOME"
  [ -n "${WORK:-}" ] && rm -rf "$WORK"
  true
}

# --- fixtures ---------------------------------------------------------------

# A git project that declares protected paths, with one tracked commit so
# worktrees can be added from it.
mkproject() {
  local r="$1"
  mkdir -p "$r/.claude" "$r/home/hooks" "$r/scripts" "$r/docs"
  git init -q "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  printf '{"protected":["home/**","scripts/**",".github/**"]}\n' >"$r/.claude/gate.json"
  printf 'x\n' >"$r/docs/readme.md"
  git -C "$r" add -f .claude/gate.json docs/readme.md
  git -C "$r" commit -q -m "fixture"
}

mkmarker() {
  printf '{"id":"AB#500","branch":"%s"}\n' "${2:-feat/x}" >"$1/.claude/wi-context.json"
}

# A marker that names its writer — what the drain writes once parallel tracks
# are in flight (change-flow.md § The work-item marker).
mkmarker_runner() {  # mkmarker_runner <dir> <runner-id>
  jq -n --arg r "$2" '{id:"AB#500", branch:"feat/x", runner:$r}' \
    >"$1/.claude/wi-context.json"
}

# A repository whose default branch is deliberately NOT 'main', published to a
# local bare origin so origin/HEAD resolves the same way it does in a real clone.
mkrepo_default() {
  local r="$1" name="$2"
  git init -q --bare -b "$name" "$r.origin.git"
  git init -q -b "$name" "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  git -C "$r" commit -q --allow-empty -m init
  git -C "$r" remote add origin "$r.origin.git"
  git -C "$r" push -q origin "$name"
  git -C "$r" remote set-head origin -a >/dev/null
}

# --- hook drivers -----------------------------------------------------------

gate() {  # gate <tool> <file-path>
  printf '{"tool_name":"%s","tool_input":{"file_path":"%s"}}' "$1" "$2" \
    | "$HOOKS/gate-tracked-edit.sh"
}

guard() {  # guard <cwd> <command>
  guard_input "$2" | guard_hook "$1"
}

guard_input() {  # guard_input <command> — the hook-contract JSON guard sends
  printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(jq -Rn --arg c "$1" '$c')"
}

guard_hook() {  # guard_hook <cwd> — the guard, run from <cwd>, its input on stdin
  ( cd "$1" && "$HOOKS/guard-default-branch.sh" )
}

session() {  # session <cwd>
  printf '{"cwd":"%s","source":"startup"}' "$1" | "$HOOKS/session-context.sh"
}

log_lines() {
  [ -f "$LOG" ] || { echo 0; return; }
  wc -l <"$LOG" | tr -d ' '
}

# --- REQ-871: git -C "$VAR" resolved against a literal earlier assignment ----
#
# The guard looks a `-C "$NAME"` up against a plain NAME=/absolute/path made
# earlier on the line; it never expands anything. These fixtures pin every way
# that lookup could name a directory the shell would NOT be in when git runs.
# Each one is a commit the guard would wrongly ALLOW if it resolved: the
# session's checkout ($R) is on its default branch, the assigned path ($F) is a
# feature worktree, and when the assignment has not happened `git -C ""` commits
# in the cwd — on the default branch.

mk_wt_fixture() {
  R="$WORK/session"
  mkrepo_default "$R" trunk
  F="$WORK/item-wt"
  git -C "$R" worktree add -q -b fix/item "$F"
}

# expect_refused <command>... — every command is denied from $R.
expect_refused() {
  local c
  for c in "$@"; do
    run guard "$R" "$c"
    [ "$status" -eq 2 ] || { echo "expected refusal for: $c (got $status: $output)"; return 1; }
  done
}

# --- AB#741: spellings a case-insensitive filesystem resolves to a protected path
#
# On APFS (the macOS default) Board.env IS board.env, .claude/WORKTREES IS
# .claude/worktrees, and gate.j<U+017F>on (long s) IS gate.json. The gate used to
# judge the caller's spelling, so each of those wrote a protected file with no
# work-item context. These assertions hold on case-sensitive Linux CI too (where
# the gate deliberately over-protects a differently-cased sibling). Where the
# answer depends on whether the alias can EXIST on disk, the test asserts both
# outcomes by filesystem, or skips with that reason where it cannot exist.

LONG_S=$'\xc5\xbf'   # U+017F LATIN SMALL LETTER LONG S — APFS folds it to 's'

# 0 when $WORK lives on a case-insensitive filesystem.
fs_case_insensitive() {
  mkdir -p "$WORK/casefold-probe"
  [ -d "$WORK/CASEFOLD-PROBE" ]
}

gate_json() {  # gate_json <tool> <file-path> — the path JSON-encoded, any bytes
  gate_input "$1" "$2" | "$HOOKS/gate-tracked-edit.sh"
}

gate_input() {  # gate_input <tool> <file-path> — the hook-contract JSON gate_json sends
  jq -cn --arg t "$1" --arg p "$2" '{tool_name:$t, tool_input:{file_path:$p}}'
}

mkproject_741() {
  mkproject "$1"
  printf '{"protected":["home/**","scripts/**","board.env","forge.env",".claude/gate.json",".claude/requirements.json"]}\n' \
    >"$1/.claude/gate.json"
  printf 'x\n' >"$1/board.env"
  printf '{}\n' >"$1/.claude/requirements.json"
}

# --- AB#629 / AB#698: runtime-currency gate on the merge-to-main action ------
#
# REQ-710 — the runtime is judged at the checkout it is PROJECTED FROM, against
#           the merged repo's LOCAL origin/<default>, offline, and no code from
#           either repository ever runs.
# REQ-711 — its bypass is an Operator-created, single-use, repo-bound, expiring,
#           verifiably recorded file; the agent cannot create it.
#
# The fixtures build a minimal REAL harness (the hook, lib.sh, projection.list
# and install.sh under test, copied from this tree), publish it to a bare
# "origin", clone it as the projection source $SRC, and project $SRC into the
# throwaway $HOME through its own install.sh's projection step. The hook is then
# invoked through $HOME/.claude/hooks — the symlink Claude Code runs — so the
# projection source is resolved exactly as it is in a session.
#
# WHICH LAYOUT, AND WHY (AB#1037). The judgment under test
# (hook_runtime_currency, lib.sh) derives the projection source from the hook's
# own resolved path and requires it to be the top of a git CHECKOUT. Since
# REQ-1029/REQ-1045 the installer puts a published RELEASE into effect instead —
# a tree exported WITHOUT .git under ~/.claude-harness/releases/<tag> — and a
# plain `install.sh` only repairs that release, never installs the clone it runs
# from. On a release-installed runtime the hook cannot determine its source at
# all (open under AB#1037; home/hooks is out of this fixture's reach). These
# suites test the judgment of a runtime projected from a checkout, so the
# fixture lays that LEGACY link layout down directly: install.sh is sourced with
# no arguments (its documented test affordance; LINK_ROOT then defaults to the
# checkout it sits in) and only project_tree runs. No machine reaches this
# layout through install.sh any more, and `install.sh --check` rightly fails on
# it; the fixture's own control is the hook's judgment instead (below).

# Direct invocation of THIS tree's hook (no projection).
currency_gate() {  # currency_gate <cwd> <command>
  printf '{"tool_name":"Bash","tool_input":{"command":%s},"cwd":"%s"}' \
    "$(jq -Rn --arg c "$2" '$c')" "$1" | "$HOOKS/gate-runtime-currency.sh"
}

# The PROJECTED hook — the code path a session actually runs.
currency_hook() {  # currency_hook <cwd> <command> [hook]
  printf '{"tool_name":"Bash","tool_input":{"command":%s},"cwd":"%s"}' \
    "$(jq -Rn --arg c "$2" '$c')" "$1" | "${3:-$HOME/.claude/hooks/gate-runtime-currency.sh}"
}

_clone() {  # _clone <from> <to>
  git clone -q "$1" "$2"
  git -C "$2" config user.email t@t; git -C "$2" config user.name t
  git -C "$2" config commit.gpgsign false
}

# A script that, if it is EVER executed, leaves $WORK/PWNED behind.
_pwn_script() {  # _pwn_script <path>
  mkdir -p "$(dirname "$1")"
  printf '#!/usr/bin/env bash\ntouch "%s/PWNED"\nexit 0\n' "$WORK" >"$1"
  chmod +x "$1"
}

# Sets UP (bare origin) and SRC (the projection source, projected into $HOME in
# the legacy checkout layout: WHICH LAYOUT, above).
_harness_fixture() {
  local seed="$WORK/seed"
  mkdir -p "$seed/home/hooks" "$seed/home/agents" "$seed/home/skills/s1" \
    "$seed/scripts/boards" "$seed/scripts/forge" "$seed/scripts/git-hooks" \
    "$seed/templates" "$seed/docs"
  cp "$HOOKS/lib.sh" "$HOOKS/gate-runtime-currency.sh" "$HOOKS/projection.list" "$seed/home/hooks/"
  cp "$REPO_ROOT/scripts/install.sh" "$seed/scripts/install.sh"
  # AB#664: install.sh fails on a missing external-skills allowlist, so the
  # seed carries the shipped empty artifact (s1 is first-party and needs no entry).
  printf '{"schema":"skills-allowlist/v1","allow":[]}\n' >"$seed/scripts/skills-allowlist.json"
  printf '# fixture\n' >"$seed/home/CLAUDE.md"
  printf 'agent v1\n' >"$seed/home/agents/a.md"
  printf -- '---\nname: s1\ndescription: fixture\n---\n' >"$seed/home/skills/s1/SKILL.md"
  # The sandbox on: install.sh rolls out no release without it (AB#1039).
  printf '{"permissions":{"deny":[]},"sandbox":{"enabled":true},"hooks":{"PreToolUse":[]}}\n' >"$seed/home/settings.base.json"
  printf '{}\n' >"$seed/home/settings.machine.example.json"
  printf '#!/usr/bin/env bash\n' >"$seed/scripts/boards/port.sh"
  printf '#!/usr/bin/env bash\n' >"$seed/scripts/forge/port.sh"
  printf '#!/usr/bin/env bash\necho queue\n' >"$seed/scripts/forge/queue.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$seed/scripts/git-hooks/pre-commit"
  chmod +x "$seed"/home/hooks/*.sh "$seed"/scripts/*.sh "$seed"/scripts/*/*.sh "$seed/scripts/git-hooks/pre-commit"
  printf 't\n' >"$seed/templates/t.md"
  printf 'notes v1\n' >"$seed/docs/notes.md"
  printf 'cache/\n' >"$seed/.gitignore"          # an unanchored ignore, as in the real repo
  : >"$seed/secrets.env.example"
  git init -q -b main "$seed"
  git -C "$seed" config user.email t@t; git -C "$seed" config user.name t
  git -C "$seed" config commit.gpgsign false
  git -C "$seed" add -A; git -C "$seed" commit -qm base
  UP="$WORK/up.git"
  git clone -q --bare "$seed" "$UP"
  SRC="$WORK/src"
  _clone "$UP" "$SRC"
  # The legacy checkout layout (WHICH LAYOUT, above), never a plain install.
  # RUN_WORK stands in for the work directory main makes in the store (AB#1056).
  mkdir -p "$WORK/run-work"
  ( cd / && bash -c 'f="$1" w="$2"; set --; . "$f"; RUN_WORK="$w"; project_tree' _ "$SRC/scripts/install.sh" "$WORK/run-work" ) \
    >"$WORK/install.out" 2>&1 || { cat "$WORK/install.out"; return 1; }
  # The control `install.sh --check` used to be: the runtime just laid down is
  # judged current from $SRC by this tree's own (read-only) judgment, so a
  # fixture that projected nothing, or the wrong thing, fails here rather than
  # as a misleading verdict inside the test.
  bash -c '. "$1/lib.sh"; hook_runtime_currency "$2" "$2"; rc=$?; printf "%s\n" "$HOOK_CURRENCY_REASON"; exit $rc' \
    _ "$HOOKS" "$SRC" >"$WORK/check.out" 2>&1 \
    || { cat "$WORK/install.out" "$WORK/check.out"; return 1; }
}

# Publish a commit to the origin from a scratch clone: <path> <content|--delete>.
_advance_origin() {
  local P="$WORK/pusher"
  [ -d "$P" ] || _clone "$UP" "$P"
  git -C "$P" pull -q
  if [ "$2" = "--delete" ]; then git -C "$P" rm -rq "$1"; else printf '%s\n' "$2" >"$P/$1"; fi
  git -C "$P" add -A; git -C "$P" commit -qm "advance $1"
  git -C "$P" push -q origin HEAD
}

# A worktree (the change being merged) of a clone: <clone> <worktree>.
_change_worktree() {
  git -C "$1" worktree add -q -b "feat/x$RANDOM" "$2"
  printf 'notes v2\n' >"$2/docs/notes.md"
  git -C "$2" add -A; git -C "$2" commit -qm change
}

# Operator-style authorization: <gate> <reason> <seconds from now> [repo].
_override_file() {
  mkdir -p "$HOME/.claude"
  jq -n --arg g "$1" --arg r "$2" --argjson s "$3" --arg repo "${4:-$SRC}" \
    '{gate:$g, repo:$repo, reason:$r, expires:((now+$s)|strftime("%Y-%m-%dT%H:%M:%SZ"))}' \
    >"$HOME/.claude/gate-override.json"
}

INTEGRATE="bash scripts/forge/queue.sh integrate"
OVR() { printf '%s' "$HOME/.claude/gate-override.json"; }

# --- cost bounds: CPU time, and a hang guard that kills (AB#881) -------------
#
# A hook the harness kills on its timeout lets the command through, so the
# timing tests bound how much work a hook does on its largest inputs -- bounds
# that say "not quadratic", nothing finer. They bound the hook's CPU time (user
# + sys of the hook and of every child it waited for), not the wall clock: a
# loaded host (the bar's --jobs pool, several bars on one machine) slows the
# clock while the work stays the same, which is how the wall-clock bounds
# flaked (AB#785).
#
# CPU time cannot see a hook that WAITS -- a sleep, a blocked read, a git or jq
# child stuck on a lock: it reads as cheap however long it takes. The hang
# guard is the ONLY bound on that: a run still going after GATE_HOOKS_HANG_S
# seconds of wall time is killed, its whole process group with it, and
# reported as killed, which every caller asserts did not happen. Why 45 s:
# Claude Code kills a command hook at its timeout, 60 s by default, and
# home/settings.base.json sets no `timeout` on these hooks, so a hook that
# stalls long enough to be killed there -- letting the command through -- must
# fail its test here: the guard sits below 60 s. It is still about ten times
# the slowest real run on these inputs (3-4 s of wall time for the REQ-710
# dense test beside 12 CPU burners), so a loaded host does not trip it. What
# stays unseen is a stall SHORTER than 45 s, in practice a hook's git or jq
# child waiting on a lock; no fixture here makes one wait.
# gate-hooks-drivers.bats pins the 45 below that 60 and tests the drivers.
GATE_HOOKS_HANG_S=45

# _guarded <stdin-file> <out> <status-file> <command> [args...] — the measured
# subject of both drivers below (cpu_ms runs it). Runs the command with
# <stdin-file> on its stdin and its stdout and stderr merged into <out>, as
# bats's `run` merges them, with errexit and pipefail off, as under `run`
# (cpu_ms's subshell turns both on). Writes "<exit status> <killed: 0|1|2>" to
# <status-file> (killed 1: the hang guard's time ran out; 2: the command exited
# but left a process in its group, which was then killed; every caller asserts
# 0), then returns 0, so cpu_ms measures a run that ends in a denial
# (exit 2) rather than refusing it. Returns 70 (a measurement failure, before
# the command starts) when the guard cannot be armed.
#
# The command runs as a background job in a process group of its own (job
# control is on only while it starts) and this shell waits for it, so the
# `times` cpu_ms reads holds the command's CPU and that of every child it
# waited for, plus the watchdog's start-up (one perl, a few ms). The watchdog
# (_gh_watch) sends this shell SIGUSR1 at GATE_HOOKS_HANG_S; the trap ends the
# wait and, if the command is still running, its WHOLE group -- the command,
# its pipeline, a git or jq child -- gets SIGKILL: exit status 137, killed 1.
# KILL, not TERM: nothing in the group can ignore it, so nothing survives to
# hold a file open, and no grace period needs timing. A fired watchdog is a
# timeout (killed 1) even when the command had already ended, and
# _cpu_guarded counts a run whose wall time reached GATE_HOOKS_HANG_S as one
# too, so a watchdog that never fired (a broken perl, a signal that came
# before the wait) cannot pass a stall. A command that never returns with no
# working watchdog still blocks the wait: that is left to the runner's own
# timeout.
#
# Which process is signalled: the group (`kill -- -<pgid>`), and only while
# bash's job table still shows the command running. Bash marks it done only
# when it reaps it, and neither its pid nor its group id can be reused before
# that; a recycled pid is outside the group anyway unless it has become a
# group leader. If the group kill fails, the command's own pid -- still this
# shell's unreaped child -- so the wait that follows is bounded. The window
# left is between the job-table read and the kill, two builtins apart. After
# the command is reaped, its group is probed once more: a member still alive
# (a child it started and did not wait for) is killed with the group and the
# run reported as killed 2. fd 3 (bats's output stream) is closed for the
# command and the watchdog, so nothing they leave behind holds a test open.
# A descendant that leaves the group (setsid, job control of its own) is out of
# reach; no hook here starts one.
# DEFERRED: AB#969 — group-escape-evidence-gap
_guarded() {
  local in="$1" out="$2" sf="$3" hp rc=0 killed=0
  shift 3
  case "$GATE_HOOKS_HANG_S" in
    '' | *[!0-9]*)
      echo "_guarded: GATE_HOOKS_HANG_S='${GATE_HOOKS_HANG_S}' is not a whole number of seconds" >&2
      return 70 ;;
  esac
  if ! command -v perl >/dev/null 2>&1; then
    echo "_guarded: the hang guard's watchdog needs perl, which is not on PATH" >&2
    return 70
  fi
  _gh_fired=0
  trap '_gh_fired=1' USR1
  set -m
  { set +e +o pipefail; "$@"; } <"$in" >"$out" 2>&1 3>&- &
  hp=$!
  set +m
  _gh_watch "$GATE_HOOKS_HANG_S"
  # 2>/dev/null: bash 3.2 reports a job a signal ended ("Killed: 9") here.
  wait "$hp" 2>/dev/null || rc=$?
  if [ "$_gh_fired" -eq 1 ]; then
    # The guard's time is up: a timeout, whether the command is still running
    # or ended just before the watchdog fired, or the signal came early and the
    # wait above blocked until the command ended on its own.
    killed=1
    # The wait was cut short (rc is 128 + SIGUSR1, not the command's).
    if _gh_running "$hp" "$sf.jobs"; then
      # The group; if that fails (the job got no group of its own), the
      # command's own pid -- still this shell's unreaped child -- so the wait
      # below ends.
      # DEFERRED: AB#969 — untested-fallback (the pid kill)
      kill -KILL -- "-$hp" 2>/dev/null || kill -KILL "$hp" 2>/dev/null || true
    fi
    rc=0
    # DEFERRED: AB#969 — status-lost-at-race, guard-arming-unchecked
    wait "$hp" 2>/dev/null || rc=$?
  fi
  # The command is reaped; anything still in its group is a child it left
  # behind (`sleep &`), holding its output open. Claude Code waits for a hook's
  # output to close, so that is a stall this run would not otherwise show: kill
  # the group and report it (killed 2). While a member lives, the group id
  # cannot be reused, so the probe reaches only the command's own group.
  # DEFERRED: AB#969 — zombie-probe-race, pid-reuse-window, overclaiming-comment
  if kill -0 -- "-$hp" 2>/dev/null; then
    kill -KILL -- "-$hp" 2>/dev/null || true
    if [ "$killed" -eq 0 ]; then killed=2; fi
  fi
  if _gh_running "$_gh_wd" "$sf.jobs"; then kill "$_gh_wd" 2>/dev/null || true; fi
  wait "$_gh_wd" 2>/dev/null || true
  printf '%s %s\n' "$rc" "$killed" >"$sf"
}

# _gh_watch <seconds> — _guarded's watchdog, started in the background (pid in
# _gh_wd): after <seconds> it sends SIGUSR1 to the shell that started it, but
# only if that shell is still its parent -- perl asks the kernel (getppid), so
# a watchdog that outlived its shell never signals whatever reused that pid.
_gh_watch() {
  # shellcheck disable=SC2016  # perl's own variables
  perl -e 'my $p = getppid(); sleep $ARGV[0]; kill "USR1", $p if getppid() == $p' "$1" \
    </dev/null >/dev/null 2>&1 3>&- &
  _gh_wd=$!
}

# _gh_running <pid> <scratch-file> — 0 while bash's job table shows the
# background job <pid> running (not yet reaped).
_gh_running() {
  local p
  jobs -pr >"$2"
  while IFS= read -r p; do
    if [ "$p" = "$1" ]; then return 0; fi
  done <"$2"
  return 1
}

# _cpu_guarded <stdin-file> <out> <command> [args...] — runs the command through
# _guarded, measured by cpu_ms. Sets _g_cpu (its CPU milliseconds), _g_rc (its
# exit status), _g_killed (0, or 1 for a timeout, 2 for a process left behind:
# _guarded) and _g_el (elapsed whole seconds: the log line, and compared to
# GATE_HOOKS_HANG_S only -- nothing else bounds it). A run that was not
# measured returns 1, saying why, which ends the test. Call it plainly -- never
# under `run`, in a condition or beside && / || (cpu_ms refuses there).
_cpu_guarded() {
  local in="$1" out="$2" st="$WORK/guarded.st" start ms mrc
  shift 2
  _g_cpu=""; _g_rc=""; _g_killed=""
  rm -f "$st"
  start=$SECONDS
  cpu_ms_try ms mrc /dev/null _guarded "$in" "$out" "$st" "$@"
  _g_el=$((SECONDS - start))
  if [ "$mrc" -ne 0 ]; then
    echo "'$1' was not measured (cpu_ms exit ${mrc}; its message is on stderr)"
    return 1
  fi
  _g_cpu="$ms"
  read -r _g_rc _g_killed <"$st"
  # A run that took the guard's time is a timeout even when the watchdog never
  # fired (a perl that exits at once, a signal that came before the wait).
  # DEFERRED: AB#969 — seconds-granularity, stale-doc (the "log only" docs)
  if [ "$_g_el" -ge "$GATE_HOOKS_HANG_S" ] && [ "$_g_killed" -eq 0 ]; then _g_killed=1; fi
}

# _cpu_run <stdin-file> <command> [args...] — bats's `run`, measured: sets
# $status, $output and $lines as `run` does (stderr merged into stdout; $lines
# without the empty lines), $cpu to the command's CPU milliseconds (user + sys
# of the command and of every child it waited for -- the hook, its jq and git),
# $killed (0, or 1 or 2 as _cpu_guarded's _g_killed; the caller asserts 0) and $wall
# (elapsed whole seconds, for the log line only). The input is a FILE, so the
# caller encodes its fixture before the measurement (guard_input, gate_input):
# only the hook's own work is counted, never the jq that built its JSON. Call
# it plainly, as _cpu_guarded.
# DEFERRED: AB#969 — stale-doc ($wall "for the log line only")
_cpu_run() {
  local in="$1"
  shift
  _cpu_guarded "$in" "$WORK/cpu-run.out" "$@"
  # Read by the caller, not here.
  # shellcheck disable=SC2034
  cpu="$_g_cpu" status="$_g_rc" killed="$_g_killed" wall="$_g_el"
  output="$(cat "$WORK/cpu-run.out")"
  # as bats's run splits them (no --keep-empty-lines)
  # shellcheck disable=SC2034
  IFS=$'\n' read -d '' -r -a lines <<<"$output" || true
}

# The REQ-710 timing tests measure under EVERY bash the hook may run under:
# macOS /bin/bash 3.2 (where array indexing and appends walk from the head) and
# the PATH bash.
# _timed_hook <bash> <json-file> — runs the projected currency hook under
# <bash>, the JSON on its stdin, output in $WORK/t.out, through _cpu_guarded.
# Sets _rc (the hook's exit status), _cpu_ms (its CPU milliseconds), _killed
# (0, or 1 or 2 as _cpu_guarded's _g_killed) and _el (elapsed whole seconds, for the log
# line only). The caller asserts _killed = 0 and its bound on _cpu_ms.
# DEFERRED: AB#969 — stale-doc (_el "for the log line only")
_timed_hook() {
  _cpu_guarded "$2" "$WORK/t.out" "$1" "$HOME/.claude/hooks/gate-runtime-currency.sh"
  _cpu_ms="$_g_cpu" _rc="$_g_rc" _killed="$_g_killed" _el="$_g_el"
}

# _dense_json <bytes> <tail> <cwd> [unit] — a command of short words (default
# unit "a ", or e.g. "a;" for one token per byte) padded to <bytes>, ending in
# <tail>, as hook input in $WORK/dense.json; the raw command in $WORK/cmd.
_dense_json() {
  awk -v n="$1" -v u="${4:-a }" 'BEGIN { s = ""; while (length(s) < n) s = s u u u u u u u u; printf "%s", substr(s, 1, n) }' >"$WORK/pad"
  { cat "$WORK/pad"; printf '%s' "$2"; } >"$WORK/cmd"
  jq -Rs --arg cwd "$3" '{tool_name:"Bash",tool_input:{command:.},cwd:$cwd}' <"$WORK/cmd" >"$WORK/dense.json"
}
_bashes() {  # the bashes to measure under: /bin/bash when present, and PATH's
  [ -x /bin/bash ] && printf '%s\n' /bin/bash
  command -v bash
}
QSPLIT='; bash scripts/forge/q"ueue.sh" integ"rate"'
