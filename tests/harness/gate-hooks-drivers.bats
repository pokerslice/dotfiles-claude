#!/usr/bin/env bats
#
# AB#881 — the cost-bound drivers in gate-hooks-helpers.bash (_cpu_run,
# _timed_hook), tested with stub hooks, and the pins that keep the pooled
# gate-hooks suites off the wall clock. The REQ-480, REQ-478 and REQ-710 cost
# bounds are only as good as these drivers: a driver that stopped counting the
# hook's children, or measured outside the shell that waits for it, would make
# every bound pass for the wrong reason, and a hang guard that missed the
# hook's children would leave a stalled hook hanging the run. No requirement is
# claimed here: this file tests the test machinery.
#
# The shared setup/teardown ($WORK, $HOME) and the drivers live in
# gate-hooks-helpers.bash.
#
# shellcheck disable=SC2154,SC2030,SC2031,SC2016
# SC2154: the drivers set $cpu, $wall, $killed, $_cpu_ms, $_rc, $_el, $_killed.
# SC2030/SC2031: each test sets its own GATE_HOOKS_HANG_S, as intended.
# SC2016: the single-quoted fixture lines are meant literally.

load gate-hooks-helpers

# --- stub hooks ---------------------------------------------------------------

# _burn_stub <path> — a hook that reads one line of its input, has a child burn
# at least 500 ms of that child's own user CPU, prints two lines with an empty
# one between (the last on stderr) and exits 3.
_burn_stub() {
  mkdir -p "$(dirname "$1")"
  cat >"$1" <<'EOF'
#!/usr/bin/env bash
IFS= read -r line || true
perl -e '1 while (times)[0] < 0.5'
echo "in=$line"
echo
echo "to stderr" >&2
exit 3
EOF
  chmod +x "$1"
}

# _sleep_stub <path> [seconds] — a hook that waits 2 s (or [seconds]), uses
# next to no CPU, and allows.
_sleep_stub() {
  mkdir -p "$(dirname "$1")"
  printf '#!/usr/bin/env bash\nsleep %s\nexit 0\n' "${2:-2}" >"$1"
  chmod +x "$1"
}

# _hang_stub <path> — a hook that never returns: it ignores TERM, HUP and INT
# (so do its children, which inherit that), and blocks on a pipeline whose two
# children hold its stdout and stderr open. Each process writes its pid beside
# the stub (leader.pid, sleep.pid, cat.pid).
_hang_stub() {
  mkdir -p "$(dirname "$1")"
  cat >"$1" <<'EOF'
#!/usr/bin/env bash
trap '' TERM HUP INT
d="$(cd "$(dirname "$0")" && pwd)"
echo "$$" >"$d/leader.pid"
sh -c 'echo "$$" >"$1/sleep.pid"; exec sleep 600' _ "$d" | sh -c 'echo "$$" >"$1/cat.pid"; exec cat' _ "$d"
EOF
  chmod +x "$1"
}

# _leaver_stub <path> — a hook that says whether fd 3 (bats's output stream) is
# open in it, starts a child it never waits for -- `sleep 30`, holding the
# hook's stdout and stderr, and fd 3 if the hook has it -- writes the child's
# pid beside the stub (child.pid) and exits 0 at once.
_leaver_stub() {
  mkdir -p "$(dirname "$1")"
  cat >"$1" <<'EOF'
#!/usr/bin/env bash
d="$(cd "$(dirname "$0")" && pwd)"
if { : >&3; } 2>/dev/null; then echo fd3=open; else echo fd3=closed; fi
sleep 30 &
echo "$!" >"$d/child.pid"
exit 0
EOF
  chmod +x "$1"
}

# _gone <pid> — 0 once <pid> no longer exists, polling for up to about 10 s: a
# killed child is reaped by init, not at once, and exists until it is.
_gone() {
  local _
  for _ in $(seq 1 100); do
    kill -0 "$1" 2>/dev/null || return 0
    sleep 0.1
  done
  return 1
}

# _assert_tree_gone <dir> — every process _hang_stub recorded in <dir> is gone.
_assert_tree_gone() {
  local n p
  for n in leader sleep cat; do
    [ -s "$1/$n.pid" ] || { echo "the stub never recorded its ${n} pid"; return 1; }
    p="$(cat "$1/$n.pid")"
    _gone "$p" || { echo "the stub's ${n} (pid ${p}) survived the hang guard"; return 1; }
  done
}

# --- the measurement ----------------------------------------------------------

@test "AB#881: _cpu_run reads the CPU of the command and of the children it waits for, and sets status, output and lines as run does" {
  _burn_stub "$WORK/burn"
  printf 'hello\n' >"$WORK/in"
  lines=(stale stale stale stale)   # a previous run's lines must not survive
  _cpu_run "$WORK/in" "$WORK/burn"
  echo "status=$status cpu=${cpu}ms wall=${wall}s killed=$killed output=[$output] lines=${#lines[@]}"
  [ "$killed" -eq 0 ]
  [ "$status" -eq 3 ]
  # the child's 500 ms of user CPU alone: a driver that did not wait for the
  # command (or read `times` outside the shell that did) reads a few ms here
  [ "$cpu" -ge 500 ]
  [ "$output" = $'in=hello\n\nto stderr' ]
  [ "${#lines[@]}" -eq 2 ]
  [ "${lines[0]}" = "in=hello" ]
  [ "${lines[1]}" = "to stderr" ]
}

@test "AB#881: _cpu_run reads a command that waits as near-zero CPU, not as its wall time" {
  _sleep_stub "$WORK/sleeper"
  : >"$WORK/in"
  _cpu_run "$WORK/in" "$WORK/sleeper"
  echo "status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
  [ "$killed" -eq 0 ]
  [ "$status" -eq 0 ]
  # 2 s asleep: a wall-clock reading is at least 2000
  [ "$cpu" -lt 1000 ]
}

@test "AB#881: _timed_hook reads the hook's CPU and that of its children, and a waiting hook as near-zero CPU" {
  local hook="$HOME/.claude/hooks/gate-runtime-currency.sh" b
  b="$(command -v bash)"
  printf 'hello\n' >"$WORK/in.json"
  _burn_stub "$hook"
  _timed_hook "$b" "$WORK/in.json"
  echo "burn: cpu=${_cpu_ms}ms elapsed=${_el}s rc=$_rc killed=$_killed"; cat "$WORK/t.out"
  [ "$_killed" -eq 0 ]
  [ "$_rc" -eq 3 ]
  [ "$_cpu_ms" -ge 500 ]
  grep -qx 'in=hello' "$WORK/t.out"
  _sleep_stub "$hook"
  _timed_hook "$b" "$WORK/in.json"
  echo "sleep: cpu=${_cpu_ms}ms elapsed=${_el}s rc=$_rc killed=$_killed"
  [ "$_killed" -eq 0 ]
  [ "$_rc" -eq 0 ]
  [ "$_cpu_ms" -lt 1000 ]
}

# --- the hang guard -------------------------------------------------------------

@test "AB#881: the hang guard kills a _cpu_run command that never returns, with every process in its group, and the run returns" {
  GATE_HOOKS_HANG_S=5
  _hang_stub "$WORK/hang/stub"
  : >"$WORK/in"
  _cpu_run "$WORK/in" "$WORK/hang/stub"
  echo "status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
  [ "$killed" -eq 1 ]
  [ "$status" -eq 137 ]   # SIGKILL: the stub ignores TERM
  # promptly: at the guard, not at the stub's 600 s
  [ "$wall" -lt $((GATE_HOOKS_HANG_S + 20)) ]
  # its children too, which hold its stdout and stderr: one left behind would
  # keep running, and one holding bats's output stream would hold the test open
  _assert_tree_gone "$WORK/hang"
}

@test "AB#881: the hang guard kills a _timed_hook hook that never returns under every bash, with every process in its group" {
  local hook="$HOME/.claude/hooks/gate-runtime-currency.sh" d b n=0
  GATE_HOOKS_HANG_S=5
  d="$(dirname "$hook")"
  _hang_stub "$hook"
  : >"$WORK/in.json"
  while IFS= read -r b; do
    n=$((n + 1))
    rm -f "$d"/*.pid
    _timed_hook "$b" "$WORK/in.json"
    echo "bash=$b cpu=${_cpu_ms}ms elapsed=${_el}s rc=$_rc killed=$_killed"
    [ "$_killed" -eq 1 ] || return 1
    [ "$_rc" -eq 137 ] || return 1
    [ "$_el" -lt $((GATE_HOOKS_HANG_S + 20)) ] || return 1
    _assert_tree_gone "$d" || return 1
  done < <(_bashes)
  [ "$n" -ge 1 ]
}

# A watchdog that never fires (a perl on PATH that exits at once) or fires
# before the wait starts leaves the wait to end only when the command does; a
# command that stalled that long must still read as a timeout, not as a pass.
# The two faults are injected by replacing _gh_watch for this test alone.
@test "AB#881: a stall reads as a timeout when the watchdog never fired, or fired before the wait" {
  GATE_HOOKS_HANG_S=2
  _sleep_stub "$WORK/napper" 3
  : >"$WORK/in"
  # DEFERRED: AB#969 — weak-selftest (the never-fired half)
  # a watchdog that exits at once and never signals (_guarded calls it)
  # shellcheck disable=SC2329
  _gh_watch() { perl -e 1 </dev/null >/dev/null 2>&1 3>&- & _gh_wd=$!; }
  _cpu_run "$WORK/in" "$WORK/napper"
  echo "never fired: status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
  [ "$status" -eq 0 ]
  [ "$wall" -ge "$GATE_HOOKS_HANG_S" ]
  [ "$killed" -eq 1 ]
  # a watchdog whose signal reaches this shell before it starts the wait (the
  # shell held up past the guard's time): the stub's 1 s nap ends the wait,
  # well inside a guard raised to 10 s, so only the fired signal can say timeout
  GATE_HOOKS_HANG_S=10
  _sleep_stub "$WORK/napper" 1
  _gh_watch() {
    sh -c 'kill -USR1 "$PPID"'
    perl -e 'sleep 30' </dev/null >/dev/null 2>&1 3>&- &
    _gh_wd=$!
  }
  _cpu_run "$WORK/in" "$WORK/napper"
  echo "fired early: status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
  [ "$killed" -eq 1 ]
}

# A hook that exits but leaves a child holding its output open stalls Claude
# Code, which waits for the output to close, while the driver's own wait (for
# the hook's pid) returns at once. The guard probes the hook's group after the
# wait, kills what is left and reports it (killed 2). The run returns promptly
# -- a guard that left its watchdog running would return only when it fired,
# reported as a timeout -- and the hook never had fd 3, so its child cannot
# hold the test open either.
@test "AB#881: a command that exits leaving a child in its group is reported, the child killed, and the run returns at once" {
  local hook="$HOME/.claude/hooks/gate-runtime-currency.sh" d b n=0
  GATE_HOOKS_HANG_S=20
  _leaver_stub "$WORK/leave/stub"
  : >"$WORK/in"
  _cpu_run "$WORK/in" "$WORK/leave/stub"
  echo "status=$status cpu=${cpu}ms wall=${wall}s killed=$killed output=[$output]"
  [ -s "$WORK/leave/child.pid" ]
  _gone "$(cat "$WORK/leave/child.pid")" || { echo "the stub's child survived the guard"; return 1; }
  [ "$killed" -eq 2 ]
  [ "$status" -eq 0 ]
  [ "$output" = fd3=closed ]
  # neither at the watchdog nor at the child's 30 s
  [ "$wall" -lt "$GATE_HOOKS_HANG_S" ]
  d="$(dirname "$hook")"
  _leaver_stub "$hook"
  while IFS= read -r b; do
    n=$((n + 1))
    rm -f "$d/child.pid"
    _timed_hook "$b" "$WORK/in"
    echo "bash=$b cpu=${_cpu_ms}ms elapsed=${_el}s rc=$_rc killed=$_killed"; cat "$WORK/t.out"
    [ -s "$d/child.pid" ] || return 1
    _gone "$(cat "$d/child.pid")" || { echo "the hook's child survived the guard"; return 1; }
    [ "$_killed" -eq 2 ] || return 1
    [ "$_rc" -eq 0 ] || return 1
    grep -qx fd3=closed "$WORK/t.out" || return 1
    [ "$_el" -lt "$GATE_HOOKS_HANG_S" ] || return 1
  done < <(_bashes)
  [ "$n" -ge 1 ]
}

# The watchdog must not hold fd 3 either: one that outlived its shell would
# hold the test open for its whole sleep. Here fd 3 is a command
# substitution's pipe, which returns only once every holder has closed it, so
# a watchdog that kept fd 3 would be waited for -- and be gone by the time the
# substitution returned.
@test "AB#881: the hang guard's watchdog does not hold fd 3 (bats's output stream)" {
  local wd
  # DEFERRED: AB#969 — selftest-flake-window (the 10 s watchdog-alive check)
  wd="$( { _gh_watch 10; echo "$_gh_wd"; } 3>&1 )"
  [ -n "$wd" ]
  kill -0 "$wd" || { echo "the watchdog had ended: the substitution waited for it"; return 1; }
  kill "$wd"
  _gone "$wd"
}

# Claude Code kills a command hook at its `timeout`, 60 s when the hook sets
# none, and a killed hook lets the command through: the guard must fire first.
@test "AB#881: the hang guard sits below the timeout of every hook the drivers measure" {
  local h="${REPO_ROOT}/tests/harness/gate-hooks-helpers.bash" n min
  grep -qx 'GATE_HOOKS_HANG_S=45' "$h"
  [ "$GATE_HOOKS_HANG_S" -eq 45 ]
  # shellcheck disable=SC2016  # jq's own syntax
  read -r n min < <(jq -r '[.hooks.PreToolUse[].hooks[]
      | select(.command | test("/(gate-tracked-edit|guard-default-branch|gate-runtime-currency)\\.sh$"))
      | (.timeout // 60)] | "\(length) \(min)"' "${REPO_ROOT}/home/settings.base.json")
  echo "hooks=$n smallest timeout=${min}s guard=${GATE_HOOKS_HANG_S}s"
  [ "$n" -eq 3 ]
  [ "$GATE_HOOKS_HANG_S" -lt "$min" ]
}

# --- the pins -------------------------------------------------------------------

# _uncommented <file> — "<n>:<line>" per line, comment lines blanked.
_uncommented() {
  awk '{ l = $0; if (l ~ /^[[:space:]]*#/) l = ""; printf "%d:%s\n", NR, l }' "$1"
}

# _unquoted <file> — as _uncommented, and single-quoted text and \$ escapes
# removed too: a fixture string that names $SECONDS does not read the clock.
_unquoted() {
  _uncommented "$1" | awk '{ gsub(/\\\$/, ""); gsub(/'\''[^'\'']*'\''/, ""); print }'
}

# _clock_names <file>... — the names that hold the wall clock: SECONDS and its
# bash 5 siblings, `date`, and every variable assigned from one of them,
# directly or through another such variable (wall=$_g_el, _g_el=$((SECONDS -
# start))), as one ERE alternation.
_clock_names() {
  local names='SECONDS|EPOCHSECONDS|EPOCHREALTIME|date' prev="" f
  while [ "$names" != "$prev" ]; do
    prev="$names"
    for f in "$@"; do
      names="$(_unquoted "$f" | awk -v names="$names" -v seen="$names" '
        { l = $0
          while (match(l, /[A-Za-z_][A-Za-z0-9_]*=("[^"]*"|\$\(\([^)]*\)\)|[^ ;]*)/)) {
            a = substr(l, RSTART, RLENGTH); l = substr(l, RSTART + RLENGTH)
            n = a; sub(/=.*/, "", n); v = a; sub(/^[^=]*=/, "", v)
            if (v ~ ("(^|[^A-Za-z0-9_])(" names ")([^A-Za-z0-9_]|$)") && seen !~ ("(^|[|])" n "([|]|$)"))
              seen = seen "|" n } }
        END { print seen }')"
    done
  done
  printf '%s\n' "$names"
}

# _clock_bounds <names> <file> — the code lines of <file> that compare one of
# <names> (test/[ ]/[[ ]] comparators, [[ < > ]], an arithmetic (( ))), other
# than against the hang guard.
_clock_bounds() {
  _unquoted "$2" \
    | grep -E "(^|[^A-Za-z0-9_])(${1})([^A-Za-z0-9_]|$)" \
    | grep -E -- '-(lt|le|gt|ge|eq|ne)([^A-Za-z]|$)|(^|[^$])\(\(|\[\[.*[<>]' \
    | grep -v 'GATE_HOOKS_HANG_S' || true
}

# AB#881 — every gate-hooks file runs in the --jobs pool, which is sound only
# while none of them bounds the wall clock (the AB#785 flake). The cost bounds
# are on CPU time (the drivers above); the wall clock bounds nothing but the
# hang guard.
@test "AB#881: the pooled gate-hooks suites bound CPU time; nothing bounds the wall clock but the hang guard" {
  local f n=0 hits names h="${REPO_ROOT}/tests/harness/gate-hooks-helpers.bash"
  local bar="${REPO_ROOT}/scripts/drain/verification-bar.sh" ci="${REPO_ROOT}/.github/workflows/ci.yml" serial
  # no gate-hooks file in either side's serial step (each parsed non-empty)
  serial="$(awk '/_VBAR_TIMING_LABEL="serial-sensitive"/ { f = 1; next }
                 f && /_vbar_step_bats/ { print; exit }' "$bar")"
  [[ "$serial" == *port-conformance.bats* ]]
  [[ "$serial" != *gate-hooks* ]]
  serial="$(awk '/- name: BATS serial-sensitive/ { f = 1; next } f && /run:/ { print; exit }' "$ci")"
  [[ "$serial" == *port-conformance.bats* ]]
  [[ "$serial" != *gate-hooks* ]]
  names="$(_clock_names "$h")"
  echo "clock names: $names"
  [[ "|$names|" == *"|wall|"* ]] && [[ "|$names|" == *"|_el|"* ]]
  # the helpers read the wall clock for the log lines, and compare it to nothing
  hits="$(_clock_bounds "$names" "$h")"
  [ -z "$hits" ] || { echo "a wall-clock bound in gate-hooks-helpers.bash:"; echo "$hits"; return 1; }
  for f in "${REPO_ROOT}"/tests/harness/gate-hooks*.bats; do
    n=$((n + 1))
    # no gate-hooks .bats file reads the wall clock itself (comments and
    # single-quoted fixture text aside; a date format is a read however quoted)
    hits="$(_unquoted "$f" | grep -E '(^|[^A-Za-z0-9_])(SECONDS|EPOCHSECONDS|EPOCHREALTIME)([^A-Za-z0-9_]|$)' || true)"
    hits+="$(_uncommented "$f" | grep -E '(^|[^A-Za-z0-9_])g?date([^A-Za-z0-9_][^|;&]*)?%s|%\([^)]*\)T' || true)"
    [ -z "$hits" ] || { echo "wall-clock read in ${f##*/}:"; echo "$hits"; return 1; }
    # nor compares the drivers' elapsed time ($wall, $_el) but to the hang guard
    hits="$(_clock_bounds "$(_clock_names "$h" "$f")" "$f")"
    [ -z "$hits" ] || { echo "a wall-clock bound in ${f##*/}:"; echo "$hits"; return 1; }
    # and measures a hook on input encoded beforehand, never through an encoder
    hits="$(_uncommented "$f" | grep -E '_cpu_run +[^ ]+ +(guard|gate|gate_json|currency_gate|currency_hook|session)( |$)' || true)"
    [ -z "$hits" ] || { echo "the fixture's encoding measured in ${f##*/}:"; echo "$hits"; return 1; }
  done
  [ "$n" -ge 3 ]
}

# The pins above have teeth: each shape a review named as slipping past the
# earlier grep is caught, and the shapes that are not a bound are not.
@test "AB#881: the wall-clock pins catch a bound in any spelling, and spare comments and fixture text" {
  local h="${REPO_ROOT}/tests/harness/gate-hooks-helpers.bash" names f
  names="$(_clock_names "$h")"
  f="$BATS_TEST_TMPDIR/bound"
  for line in '(( wall > 5 )) || return 1' '[[ $wall < 5 ]]' '[ "$_el" -lt 10 ]' \
              '[ 10 -gt "${wall}" ]' 'if (( _el >= 3 )); then false; fi'; do
    printf '%s\n' "$line" >"$f"
    [ -n "$(_clock_bounds "$names" "$f")" ] || { echo "missed: $line"; return 1; }
  done
  # a two-line bound through a variable of the file's own
  printf 'e=$wall\n[ "$e" -lt 5 ]\n' >"$f"
  [ -n "$(_clock_bounds "$(_clock_names "$h" "$f")" "$f")" ]
  printf 's=$SECONDS\nel=$((SECONDS - s))\n(( el < 5 ))\n' >"$f"
  [ -n "$(_clock_bounds "$(_clock_names "$f")" "$f")" ]
  # not bounds: a log line, a comment, the hang guard, a fixture naming $SECONDS
  for line in 'echo "cpu=${cpu}ms wall=${wall}s"' '# [ "$wall" -lt 5 ] was the old bound' \
              '[ "$wall" -lt "$GATE_HOOKS_HANG_S" ]'; do
    printf '%s\n' "$line" >"$f"
    [ -z "$(_clock_bounds "$names" "$f")" ] || { echo "false hit: $line"; return 1; }
  done
  printf '%s\n' "guard \"\$R\" 'D=\$SECONDS; git -C \"\$D\" commit'" >"$f"
  [ -z "$(_unquoted "$f" | grep -E 'SECONDS' || true)" ]
}
