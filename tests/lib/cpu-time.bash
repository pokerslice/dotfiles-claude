#!/usr/bin/env bash
# tests/lib/cpu-time.bash — AB#878
#
# Shared CPU-time measurement for *.bats suites that bound how much work a
# command does. A wall-clock bound (`start=$SECONDS ... [ $elapsed -lt N ]`)
# measures the HOST as much as the command: the drain's verification bar runs
# suites in parallel, and several bars can share one machine, so a loaded host
# slows the clock while the work stays the same. That is how the requirement-
# adoption suite's `elapsed < 60` failed under three concurrent bars. CPU time
# is what the command itself consumed, so it is the measure a cost bound should
# carry. A wall-clock check may stay beside it only as a generous post-hoc
# elapsed assertion: it is read after the command returns, so it is not a kill
# timer and cannot end a command that never returns.
#
# CPU time does not see a command that WAITS (sleep, a blocked read): a bound
# meant to catch a stall needs a structural assertion too (count the attempts,
# or the sleeps, the subject makes).
#
# Usage, from a *.bats file (pinned by tests/harness/cpu-time.bats):
#   load '../lib/cpu-time'
#   ms="$(cpu_ms "$BATS_TEST_TMPDIR/out" my_command arg...)"   # a failure ends the test
#   cpu_ms_try ms rc "$BATS_TEST_TMPDIR/out" my_command arg...  # a failure is reported in rc
#   scales_linearly "label" my_fn "$half_input" "$full_input"
#
# All three fail LOUDLY when the measured command fails: a run that died early
# is fast, and measuring it would pass a cost bound for the wrong reason.
#
# The errexit contract. The command runs under `set -e` in its own subshell, so
# a failing step in the MIDDLE of a shell-function subject fails the
# measurement, not only a failing last step: `h() { false; echo after; }` is a
# failure, never a cheap success. Bash cannot honour that when cpu_ms itself is
# called where errexit is ignored -- on the left of && or ||, in an if / while
# / until condition, after ! -- because bash 5 carries that context into every
# subshell (bash 3.2 does not). So cpu_ms checks first, and refuses there with
# exit 64 and a message saying so, rather than measure with errexit silently
# off. Call cpu_ms plainly (`ms="$(cpu_ms ...)"`, and let a failure end the
# test), or use cpu_ms_try when the caller must act on a failure itself. Bats's
# `run` calls its command on the left of ||, so `run cpu_ms ...` is refused
# under bash 5 too.

# cpu_ms <out> <command> [args...] — the CPU milliseconds (user + system, of the
# shell and of every child it waited for) the command takes. Measured with the
# `times` builtin in a fresh subshell, whose counters start at zero, so the
# caller's own earlier work never counts. `times` prints each of its four
# fields to the millisecond, truncated, so the sum can read up to 4 ms low. The
# command's stdout goes to <out> (/dev/null to discard it); its stderr is left
# alone. A command that exits non-zero -- including a failing step inside a
# function subject (see the errexit contract above) -- is NOT measured: cpu_ms
# names it on stderr and returns the command's own exit status, printing no
# number. Exit 64: no command given, or called where errexit is ignored; 70:
# no scratch file, or `times` printed something it could not read.
#
# Background processes the command does not wait for are not counted (no
# rusage reaches the subshell for them); every subject measured here runs in
# the foreground.
cpu_ms() {
  local out="$1" dir times_f rc probe had_e="" err_trap first=""
  shift
  if [ "$#" -eq 0 ]; then
    echo "cpu_ms: no command given" >&2
    return 64
  fi
  # Turn the CALLER's errexit and ERR trap off while the subject's status is
  # collected, so a failing subject is reported here instead of ending the
  # caller first (bats sets both). Restored below, before any return.
  err_trap="$(trap -p ERR)"
  case "$-" in *e*) had_e=1 ;; esac
  set +e
  trap - ERR
  # Does `set -e` take effect in a subshell here? Not where errexit is ignored.
  # Run plainly and read $? after: an `if ( ... )` would itself ignore it.
  ( set -e; false; exit 0 )
  probe=$?
  if [ "$probe" -eq 0 ]; then
    if [ -n "$had_e" ]; then set -e; fi
    if [ -n "$err_trap" ]; then eval "$err_trap"; fi
    echo "cpu_ms: called where errexit is ignored (on the left of && or ||, in an if/while condition, after !, or under bats's run): a failing step inside '$1' would go unseen. Call it plainly, or use cpu_ms_try" >&2
    return 64
  fi
  dir="${BATS_TEST_TMPDIR:-${BATS_FILE_TMPDIR:-${TMPDIR:-/tmp}}}"
  times_f="$(mktemp "${dir}/cpu-times.XXXXXX")"
  rc=$?
  if [ "$rc" -eq 0 ]; then
    # Not in an && / || / if context: the subshell's own `set -e` holds.
    ( set -e; "$@" >"$out"; times >"$times_f" )
    rc=$?
  else
    times_f=""
    echo "cpu_ms: could not create a scratch file under ${dir}" >&2
    rc=70
  fi
  if [ -n "$had_e" ]; then set -e; fi
  if [ -n "$err_trap" ]; then eval "$err_trap"; fi
  [ -n "$times_f" ] || return 70
  if [ "$rc" -ne 0 ]; then
    rm -f "$times_f"
    # Name the command and a short first argument, never a long one: a
    # subject's argument can be a 32 KB text.
    if [ "$#" -gt 1 ] && [ "${#2}" -le 100 ]; then
      case "$2" in *[![:print:]]*) ;; *) first=" $2" ;; esac
    fi
    echo "cpu_ms: '$1${first}' (with $(($# - 1)) argument(s)) exited ${rc}; a failed run is not measured" >&2
    return "$rc"
  fi
  # `times` prints two lines of two fields each, "<min>m<sec>s": the shell's
  # user and system time, then its waited-for children's. A locale with a
  # decimal comma prints "0m0,010s"; the comma becomes a point, and awk parses
  # in the C locale, so the sum never depends on the caller's locale. Anything
  # other than exactly four such fields is a measurement failure, not a zero.
  # The + 0.5 absorbs binary floating-point error in the sum (0.123 * 1000 is
  # 122.99...), not the truncation `times` already applied.
  LC_ALL=C awk '
    { for (i = 1; i <= NF; i++) {
        f = $i
        gsub(/,/, ".", f)
        if (f !~ /^[0-9]+m[0-9]+(\.[0-9]+)?s$/) { bad = 1; next }
        split(f, p, "m"); sub(/s$/, "", p[2])
        t += p[1] * 60 + p[2]; n++ } }
    END { if (bad || n != 4) exit 1; printf "%d\n", t * 1000 + 0.5 }' "$times_f" || {
    echo "cpu_ms: could not read the times output for '$1': $(tr '\n' ' ' <"$times_f")" >&2
    rm -f "$times_f"
    return 70
  }
  rm -f "$times_f"
}

# cpu_ms_try <ms-var> <rc-var> <out> <command> [args...] — cpu_ms for a caller
# that must act on a failure itself (restore a fixture, add context) rather
# than end on it. Sets <ms-var> to the milliseconds (empty when the command
# failed) and <rc-var> to cpu_ms's exit status; always returns 0. Call it
# plainly, not in a condition: it runs cpu_ms with the caller's errexit and ERR
# trap off, so cpu_ms's own errexit check passes, but under bash 5 an ignoring
# context around cpu_ms_try still reaches cpu_ms, which then refuses (64).
cpu_ms_try() {
  local _ct_msv="$1" _ct_rcv="$2" _ct_ms _ct_rc _ct_e="" _ct_trap
  shift 2
  _ct_trap="$(trap -p ERR)"
  case "$-" in *e*) _ct_e=1 ;; esac
  set +e
  trap - ERR
  _ct_ms="$(cpu_ms "$@")"
  _ct_rc=$?
  if [ -n "$_ct_e" ]; then set -e; fi
  if [ -n "$_ct_trap" ]; then eval "$_ct_trap"; fi
  if [ "$_ct_rc" -ne 0 ]; then _ct_ms=""; fi
  printf -v "$_ct_msv" '%s' "$_ct_ms"
  printf -v "$_ct_rcv" '%s' "$_ct_rc"
  return 0
}

# scales_linearly <label> <fn> <half-input> <full-input> — 0 when doubling the
# input at most about doubles <fn>'s CPU time: `<fn> <full-input>` must cost
# under 3x `<fn> <half-input>` (linear work grows 2x, quadratic work 4x). <fn>
# is called with the one input argument; its stdout is discarded. Up to three
# tries, so one noisy pair cannot fail it; a superlinear subject fails every
# one. A try whose half run costs under SCALES_LINEARLY_FLOOR_MS of CPU is too
# cheap to read a ratio from, so it is retried too; three such tries are a
# failure (raise the input size), never a linear result. Returns 1, with the
# reason on stdout (bats shows it on failure), when the growth is superlinear,
# when the half run stays under the floor, or when <fn> fails on either input
# (cpu_ms's own message names the exit on stderr). Each try's numbers go to
# fd 3 (the bats progress stream) when it is open.
#
# SCALES_LINEARLY_HALF_MS and SCALES_LINEARLY_FULL_MS hold the numbers of the
# try that decided the result: the passing try on success, the last try on
# failure. A caller can hold the full run to a CPU ceiling with them without
# paying for another run (call scales_linearly directly, not in a command
# substitution, for them to reach the caller).
#
# The floor is 10 ms: ten times the 1 ms `times` resolution and above the up
# to 4 ms its four truncated fields can lose. It is a floor on the WHOLE half
# run, fixed cost included, so it only refuses a reading too coarse to divide;
# ab-822-retro-mechanisms.bats's 20 ms floor is on the size-dependent work
# alone (the fixed cost subtracted), a different quantity. A higher floor here
# would refuse the feedback-port redact subjects, whose half runs cost about
# 22 ms (jq start-up) on the reference Mac and less on a faster host.
#
# The ratio includes <fn>'s fixed cost (start-up, parsing) in both runs, which
# pulls a quadratic ratio toward 1; choose inputs large enough that the
# size-dependent work dominates, as each caller's comment records.
SCALES_LINEARLY_FLOOR_MS=10
scales_linearly() {
  local label="$1" fn="$2" half="$3" full="$4" try a b rc verdict=""
  SCALES_LINEARLY_HALF_MS=""; SCALES_LINEARLY_FULL_MS=""
  for try in 1 2 3; do
    cpu_ms_try a rc /dev/null "$fn" "$half"
    if [ "$rc" -ne 0 ]; then echo "${label}: ${fn} failed on the half input (exit ${rc})"; return 1; fi
    cpu_ms_try b rc /dev/null "$fn" "$full"
    if [ "$rc" -ne 0 ]; then echo "${label}: ${fn} failed on the full input (exit ${rc})"; return 1; fi
    # Read by the caller, not here.
    # shellcheck disable=SC2034
    SCALES_LINEARLY_HALF_MS="$a" SCALES_LINEARLY_FULL_MS="$b"
    { echo "# ${label}: ${a} -> ${b} ms CPU (try ${try})" >&3; } 2>/dev/null || true
    if [ "$a" -lt "$SCALES_LINEARLY_FLOOR_MS" ]; then
      verdict=unmeasurable
    elif [ $((b * 100)) -lt $((a * 300)) ]; then
      return 0
    else
      verdict=superlinear
    fi
  done
  if [ "$verdict" = unmeasurable ]; then
    echo "${label}: the half input cost ${a} ms CPU, under the ${SCALES_LINEARLY_FLOOR_MS} ms floor, on the last of three tries: too little to measure a ratio, not a linear result -- raise the input size"
  else
    echo "${label}: CPU time grew ${a} -> ${b} ms when the input doubled: superlinear"
  fi
  return 1
}
