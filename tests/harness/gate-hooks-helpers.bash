# tests/harness/gate-hooks-helpers.bash — shared setup, teardown, fixtures and
# hook drivers for the gate-hooks*.bats files (split by requirement, AB#793).
# Loaded with `load gate-hooks-helpers`; defines no tests.
#
# Every definition below moved here unchanged from tests/harness/gate-hooks.bats,
# except the cost-bound drivers (_cpu_run, _timed_hook), which measure CPU time
# since AB#881.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOKS="${REPO_ROOT}/home/hooks"

# CPU-time measurement (cpu_ms) for the cost bounds the drivers below carry.
load '../lib/cpu-time'

setup() {
  FAKE_HOME="$(mktemp -d)"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  WORK="$(mktemp -d)"; WORK="$(cd -P "$WORK" && pwd)"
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
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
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
  local d="$1" c="$2"
  printf '{"tool_name":"Bash","tool_input":{"command":%s}}' "$(jq -Rn --arg c "$c" '$c')" \
    | ( cd "$d" && "$HOOKS/guard-default-branch.sh" )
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
  jq -cn --arg t "$1" --arg p "$2" '{tool_name:$t, tool_input:{file_path:$p}}' \
    | "$HOOKS/gate-tracked-edit.sh"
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
# throwaway $HOME with its own install.sh. The hook is then invoked through
# $HOME/.claude/hooks — the symlink Claude Code runs — so the projection source
# is resolved exactly as it is in a session.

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

# Sets UP (bare origin) and SRC (the projection source, projected into $HOME).
_harness_fixture() {
  local seed="$WORK/seed"
  mkdir -p "$seed/home/hooks" "$seed/home/agents" "$seed/home/skills/s1" \
    "$seed/scripts/boards" "$seed/scripts/forge" "$seed/scripts/git-hooks" \
    "$seed/templates" "$seed/docs"
  cp "$HOOKS/lib.sh" "$HOOKS/gate-runtime-currency.sh" "$HOOKS/projection.list" "$seed/home/hooks/"
  cp "$REPO_ROOT/scripts/install.sh" "$seed/scripts/install.sh"
  printf '# fixture\n' >"$seed/home/CLAUDE.md"
  printf 'agent v1\n' >"$seed/home/agents/a.md"
  printf -- '---\nname: s1\ndescription: fixture\n---\n' >"$seed/home/skills/s1/SKILL.md"
  printf '{"permissions":{"deny":[]},"hooks":{"PreToolUse":[]}}\n' >"$seed/home/settings.base.json"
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
  ( cd / && bash "$SRC/scripts/install.sh" --no-mcp ) >"$WORK/install.out" 2>&1 \
    || { cat "$WORK/install.out"; return 1; }
  bash "$SRC/scripts/install.sh" --check >"$WORK/check.out" 2>&1 \
    || { cat "$WORK/check.out"; return 1; }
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

# --- cost bounds: CPU time, with a wall-clock hang guard (AB#881) -----------
#
# A hook the harness kills on its timeout lets the command through, so the
# timing tests bound how much work a hook does on its largest inputs -- bounds
# that say "not quadratic", nothing finer. They bound the hook's CPU time (user
# + sys of the hook and of every child it waited for), not the wall clock: a
# loaded host (the bar's --jobs pool, several bars on one machine) slows the
# clock while the work stays the same, which is how the wall-clock bounds
# flaked (AB#785). CPU time does not see a hook that WAITS (a sleep, a blocked
# read): the wall clock stays only as a hang guard of GATE_HOOKS_HANG_S
# seconds, far above any real run, so a stalled hook still fails its test
# rather than passing as cheap.
GATE_HOOKS_HANG_S=120

# _cpu_status <status-file> <command> [args...] — runs the command with its
# stderr merged into its stdout, as bats's `run` does, and records its exit
# status in <status-file>; returns 0 once the status is recorded, so cpu_ms
# measures a run that ends in a denial (exit 2) rather than refusing it. It
# turns pipefail off, as under `run` (cpu_ms's subshell turns it on): a hook
# that answered before reading all its input would otherwise report its
# writer's SIGPIPE in place of its own status.
_cpu_status() {
  local f="$1" rc=0
  shift
  set +o pipefail
  "$@" 2>&1 || rc=$?
  printf '%s\n' "$rc" >"$f"
}

# _cpu_run <command> [args...] — bats's `run`, measured: sets $status and
# $output as `run` does, $cpu to the command's CPU milliseconds (cpu_ms: user +
# sys of the shell running it and of every child it waited for -- the hook, its
# jq and git) and $wall to its elapsed whole seconds. Call it plainly -- never
# under `run`, in a condition or beside && / || (cpu_ms refuses there); a
# measurement failure ends the test.
_cpu_run() {
  local start
  rm -f "$WORK/cpu-run.rc"
  start=$SECONDS
  # Read by the caller, not here.
  # shellcheck disable=SC2034
  cpu="$(cpu_ms "$WORK/cpu-run.out" _cpu_status "$WORK/cpu-run.rc" "$@")"
  # shellcheck disable=SC2034
  wall=$((SECONDS - start))
  status="$(cat "$WORK/cpu-run.rc")"
  output="$(cat "$WORK/cpu-run.out")"
}

# The REQ-710 timing tests measure under EVERY bash the hook may run under:
# macOS /bin/bash 3.2 (where array indexing and appends walk from the head) and
# the PATH bash.
# _timed_hook <bash> <json-file> — runs the projected currency hook under
# <bash>, the JSON on its stdin, output in $WORK/t.out. Sets _rc (the hook's
# exit status), _cpu_ms (its CPU milliseconds, as _cpu_run's $cpu), _el
# (elapsed whole seconds) and _killed (1 when the hang guard killed it at
# GATE_HOOKS_HANG_S). The caller asserts _killed = 0 and its bound on _cpu_ms.
# A measurement failure ends the test.
#
# How: cpu_ms runs _timed_hook_body in a backgrounded subshell, leaving this
# shell free to watch the wall clock. The body starts the hook in the
# background too, records its pid for the hang guard, and waits for it, so the
# `times` cpu_ms reads holds the hook's CPU (a waited-for child) plus the
# body's few builtins -- none of this shell's polling, which is a different
# process. Killing the hook ends the body's wait, so a hung hook is reported
# (killed) instead of hanging the run.
_timed_hook() {
  local start pid hook mrc=0
  _killed=0; _rc=""; _cpu_ms=""
  rm -f "$WORK/t.pid" "$WORK/t.rc" "$WORK/t.ms"
  start=$SECONDS
  ( trap - DEBUG ERR
    cpu_ms /dev/null _timed_hook_body "$1" "$2" >"$WORK/t.ms" ) &
  pid=$!
  while kill -0 "$pid" 2>/dev/null; do
    if [ $((SECONDS - start)) -ge "$GATE_HOOKS_HANG_S" ]; then
      hook="$(cat "$WORK/t.pid" 2>/dev/null || true)"
      kill "${hook:-$pid}" 2>/dev/null || true
      _killed=1; break
    fi
    sleep 0.1
  done
  wait "$pid" || mrc=$?
  _el=$((SECONDS - start))
  if [ "$mrc" -ne 0 ]; then
    echo "_timed_hook: the hook under $1 was not measured (cpu_ms exit ${mrc}; its message is on stderr)"
    return 1
  fi
  _rc="$(cat "$WORK/t.rc")"
  _cpu_ms="$(cat "$WORK/t.ms")"
}

# _timed_hook_body <bash> <json-file> — _timed_hook's measured subject (above).
_timed_hook_body() {
  local hp rc=0
  "$1" "$HOME/.claude/hooks/gate-runtime-currency.sh" <"$2" >"$WORK/t.out" 2>&1 &
  hp=$!
  printf '%s\n' "$hp" >"$WORK/t.pid"
  wait "$hp" || rc=$?
  printf '%s\n' "$rc" >"$WORK/t.rc"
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
