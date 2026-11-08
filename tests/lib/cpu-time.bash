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
# carry. A wall-clock check may stay beside it only as a generous hang watchdog.
#
# CPU time does not see a command that WAITS (sleep, a blocked read): a bound
# meant to catch a stall needs that watchdog, or a structural assertion, too.
#
# Usage, from a *.bats file:
#   load '../lib/cpu-time'
#   ms="$(cpu_ms "$BATS_TEST_TMPDIR/out" my_command arg...)"
#   scales_linearly "label" my_fn "$half_input" "$full_input"
#
# Both helpers fail LOUDLY when the measured command fails: a run that died
# early is fast, and measuring it would pass a cost bound for the wrong reason.

# cpu_ms <out> <command> [args...] — the CPU milliseconds (user + system, of the
# shell and of every child it waited for) the command takes, rounded to the
# nearest millisecond. Measured with the `times` builtin in a fresh subshell,
# whose counters start at zero, so the caller's own earlier work never counts.
# The command's stdout goes to <out> (/dev/null to discard it); its stderr is
# left alone. A command that exits non-zero is NOT measured: cpu_ms names it on
# stderr and returns the command's own exit status, printing no number.
#
# Background processes the command does not wait for are not counted (no
# rusage reaches the subshell for them); every subject measured here runs in
# the foreground.
cpu_ms() {
  local out="$1" dir times_f rc=0
  shift
  if [ "$#" -eq 0 ]; then
    echo "cpu_ms: no command given" >&2
    return 64
  fi
  dir="${BATS_TEST_TMPDIR:-${BATS_FILE_TMPDIR:-${TMPDIR:-/tmp}}}"
  times_f="$(mktemp "${dir}/cpu-times.XXXXXX")" || {
    echo "cpu_ms: could not create a scratch file under ${dir}" >&2
    return 70
  }
  ( "$@" >"$out" && times >"$times_f" ) || rc=$?
  if [ "$rc" -ne 0 ]; then
    rm -f "$times_f"
    # Name the command, not its arguments: a subject's argument can be a
    # 32 KB text.
    echo "cpu_ms: '$1' (with $(($# - 1)) argument(s)) exited ${rc}; a failed run is not measured" >&2
    return "$rc"
  fi
  # `times` prints two lines of two fields each, "<min>m<sec>s": the shell's
  # user and system time, then its waited-for children's. A locale with a
  # decimal comma prints "0m0,010s"; the comma becomes a point, and awk parses
  # in the C locale, so the sum never depends on the caller's locale. Anything
  # other than exactly four such fields is a measurement failure, not a zero.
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

# scales_linearly <label> <fn> <half-input> <full-input> — 0 when doubling the
# input at most about doubles <fn>'s CPU time: `<fn> <full-input>` must cost
# under 3x `<fn> <half-input>` (linear work grows 2x, quadratic work 4x). <fn>
# is called with the one input argument; its stdout is discarded. Up to three
# tries, so one noisy pair cannot fail it; a superlinear subject fails every
# one. Returns 1, with the reason on stdout (bats shows it on failure), when
# the growth is superlinear, when the half run is too cheap to measure (0 ms --
# raise the input size), or when <fn> fails on either input. Each try's numbers
# go to fd 3 (the bats progress stream) when it is open, and the last try's are
# left in SCALES_LINEARLY_HALF_MS and SCALES_LINEARLY_FULL_MS, so a caller can
# hold the full run to a CPU ceiling too without paying for another run (call
# it directly, not in a command substitution, for those to reach the caller).
#
# The ratio includes <fn>'s fixed cost (start-up, parsing) in both runs, which
# pulls a quadratic ratio toward 1; choose inputs large enough that the
# size-dependent work dominates, as each caller's comment records.
scales_linearly() {
  local label="$1" fn="$2" half="$3" full="$4" try a b
  SCALES_LINEARLY_HALF_MS=""; SCALES_LINEARLY_FULL_MS=""
  for try in 1 2 3; do
    a="$(cpu_ms /dev/null "$fn" "$half")" || { echo "${label}: ${fn} failed on the half input"; return 1; }
    b="$(cpu_ms /dev/null "$fn" "$full")" || { echo "${label}: ${fn} failed on the full input"; return 1; }
    # Read by the caller, not here.
    # shellcheck disable=SC2034
    SCALES_LINEARLY_HALF_MS="$a" SCALES_LINEARLY_FULL_MS="$b"
    { echo "# ${label}: ${a} -> ${b} ms CPU (try ${try})" >&3; } 2>/dev/null || true
    if [ "$a" -eq 0 ]; then
      echo "${label}: the half input cost 0 ms CPU: too little to measure a ratio, not a linear result -- raise the input size"
      return 1
    fi
    [ $((b * 100)) -lt $((a * 300)) ] && return 0
  done
  echo "${label}: CPU time grew ${a} -> ${b} ms when the input doubled: superlinear"
  return 1
}
