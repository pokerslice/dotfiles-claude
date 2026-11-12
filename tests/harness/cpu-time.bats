#!/usr/bin/env bats
# tests/harness/cpu-time.bats — AB#878
#
# The contract of tests/lib/cpu-time.bash, the CPU-time helper the cost bounds
# in requirement-adoption, governance-profile, mock-board-vocabulary,
# feedback-port and ab-822-retro-mechanisms rely on. Its safety property is
# that it fails LOUDLY: a subject that dies early is fast, and a helper that
# measured it would pass a cost bound for the wrong reason. Pinned here:
#   - cpu_ms measures a working subject and leaves its stdout in <out>;
#   - a failing subject -- its last step, a step in the middle of a function,
#     or an early stage of a pipeline -- returns its own status, is named on
#     stderr (a long or non-printable first argument elided), and prints no
#     number;
#   - cpu_ms refuses (never measures) where errexit is ignored and the middle
#     step's failure would go unseen;
#   - a failure to write <out>, the scratch file or the times output is a
#     measurement failure (70), never blamed on the subject; `times` output it
#     cannot read is 70 too; a decimal-comma locale's output, minutes, and
#     fields whose sum needs the rounding are read right;
#   - called plainly, on every path (measured, refused, scratch failure),
#     cpu_ms leaves the caller's errexit and ERR trap as they were;
#   - the caller's DEBUG trap (bats's tracing) is not run inside the subject;
#   - cpu_ms_try reports a failure in its variables, returns 0, and leaves the
#     caller's errexit and ERR trap as they were;
#   - scales_linearly passes a linear subject, fails a quadratic one
#     ("superlinear", even when a later try is under the floor) and a subject
#     that fails on either input (never blaming the subject for a measurement
#     failure), retries a half run under the floor, fails one that stays under
#     it, and refuses -- naming the calling context, not the
#     subject -- where errexit is ignored.
#
# No Requirement: test tooling (no @verifies). Every case runs in a fresh bash
# set up the way bats runs a test body -- `set -eET`, a DEBUG trap and an ERR
# trap installed -- under every bash on the host (the PATH bash, and macOS's
# /bin/bash 3.2 when it differs), because bash 3.2 and 5 treat errexit in
# subshells differently. Small awk loops keep the file to a few seconds.
# DEFERRED: AB#964 — ~9 s on a Mac (two shells), not "a few"; the 3M/6M inputs ~tripled its CPU per bar run.
bats_require_minimum_version 1.5.0

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
LIB="${REPO_ROOT}/tests/lib/cpu-time.bash"

setup() {
  T="$BATS_TEST_TMPDIR"
  SUBJECTS="${T}/subjects.bash"
  cat >"$SUBJECTS" <<'SUBJ'
# lin <n> -- n loop steps: linear in n. quad <n> -- n * n steps.
lin() { awk -v n="$1" 'BEGIN { for (i = 0; i < n; i++) s += i; print "lin done" }'; }
quad() { awk -v n="$1" 'BEGIN { for (i = 0; i < n; i++) for (j = 0; j < n; j++) s += j }'; }
fail7() { echo partial; return 7; }
midfail() { false; echo after; }
# An early pipeline stage fails; the last stage, and the step after, succeed.
pipefail_mid() { false | cat; echo after; }
# Fails on any input over 4,500,000 / under 4,500,000.
failbig() { [ "$1" -lt 4500000 ] || return 3; lin "$1"; }
failsmall() { [ "$1" -ge 4500000 ] || return 4; lin "$1"; }
# Free on its first call ever (a builtin only), linear after: the first try's
# half run is under the floor, the second try's is not.
late() { if [ ! -e "$T/late-first" ]; then : >"$T/late-first"; return 0; fi; lin "$1"; }
# Quadratic for its first four calls (tries 1 and 2), free after (try 3 is
# under the floor).
flip() {
  local c=0
  [ ! -e "$T/flip" ] || c="$(cat "$T/flip")"
  echo $((c + 1)) >"$T/flip"
  if [ "$c" -lt 4 ]; then quad "$1"; fi
}
cheap() { :; }
# state -- the caller's errexit and ERR trap, on one line.
state() {
  local e=off
  case "$-" in *e*) e=on ;; esac
  echo "errexit=${e} err-trap=[$(trap -p ERR)]"
}
SUBJ
  # What `state` prints when nothing has changed: errexit on, the ERR trap
  # in_shell installs.
  STATE_OK="errexit=on err-trap=[trap -- 'echo ERR-fired' ERR]"
  SHELLS=(bash)
  if [ -x /bin/bash ] && [ "$(/bin/bash -c 'echo "$BASH_VERSION"')" != "$(bash -c 'echo "$BASH_VERSION"')" ]; then
    SHELLS+=(/bin/bash)
  fi
}

# in_shell <bash> <body> — <body> in a fresh <bash> set up like a bats test
# body (`set -eET`, a DEBUG trap, an ERR trap that prints ERR-fired), with the
# helper and the subjects loaded, evaluated at top level (not in a condition);
# bats's run collects status, output and stderr. A fresh process, so the ||
# context `run` calls its command in does not reach the body.
in_shell() {
  run --separate-stderr env T="$T" "$1" -c 'set -eET; trap ": traced" DEBUG; trap "echo ERR-fired" ERR; . "$1"; . "$2"; eval "$3"' _ "$LIB" "$SUBJECTS" "$2" 3>&-
}

@test "cpu_ms: a working subject is measured -- a whole number of ms on stdout, the subject's stdout in <out>" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'cpu_ms "$T/out" lin 1000000'
    [ "$status" -eq 0 ] || { echo "${sh}: exit ${status}: ${stderr}"; false; }
    [[ "$output" =~ ^[0-9]+$ ]] || { echo "${sh}: not a number: ${output}"; false; }
    [ "$output" -ge 1 ]
    [ "$(cat "$T/out")" = "lin done" ]
  done
}

@test "cpu_ms: a subject whose last step fails returns its own status, is named on stderr, and prints no number" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'cpu_ms "$T/out" fail7 an-arg'
    [ "$status" -eq 7 ] || { echo "${sh}: exit ${status}"; false; }
    [ "$output" = ERR-fired ] || { echo "${sh}: printed ${output}"; false; }
    [[ "$stderr" == *"cpu_ms: 'fail7 an-arg' (with 1 argument(s)) exited 7; a failed run is not measured"* ]]
  done
}

@test "cpu_ms: a long or non-printable first argument is not echoed in the failure message" {
  local sh long100 long101
  long100="$(printf 'x%.0s' $(seq 1 100))"
  long101="${long100}x"
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" "cpu_ms \"\$T/out\" fail7 ${long100}"
    [ "$status" -eq 7 ]
    [[ "$stderr" == *"cpu_ms: 'fail7 ${long100}' (with 1 argument(s)) exited 7"* ]] || { echo "${sh}: ${stderr}"; false; }
    in_shell "$sh" "cpu_ms \"\$T/out\" fail7 ${long101}"
    [ "$status" -eq 7 ]
    [[ "$stderr" == *"cpu_ms: 'fail7' (with 1 argument(s)) exited 7"* ]] || { echo "${sh}: ${stderr}"; false; }
    in_shell "$sh" 'cpu_ms "$T/out" fail7 "two
lines"'
    [ "$status" -eq 7 ]
    [[ "$stderr" == *"cpu_ms: 'fail7' (with 1 argument(s)) exited 7"* ]] || { echo "${sh}: ${stderr}"; false; }
  done
}

@test "cpu_ms: a step failing in the MIDDLE of a function subject fails the measurement -- never a cheap success" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'cpu_ms "$T/out" midfail'
    [ "$status" -eq 1 ] || { echo "${sh}: exit ${status}, output ${output}"; false; }
    [ "$output" = ERR-fired ]
    [[ "$stderr" == *"cpu_ms: 'midfail' (with 0 argument(s)) exited 1"* ]]
    # The step after the failure never ran.
    [ ! -s "$T/out" ]
  done
}

@test "cpu_ms: an early pipeline stage failing inside a function subject fails the measurement (pipefail)" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'cpu_ms "$T/out" pipefail_mid'
    [ "$status" -eq 1 ] || { echo "${sh}: exit ${status}, output ${output}"; false; }
    [ "$output" = ERR-fired ]
    [[ "$stderr" == *"cpu_ms: 'pipefail_mid' (with 0 argument(s)) exited 1"* ]]
    [ ! -s "$T/out" ]
  done
}

@test "cpu_ms: where errexit is ignored (an if condition, the left of ||) it never measures a subject whose middle step fails" {
  local sh body
  # bash 5 carries the ignored errexit into the subshell, so cpu_ms refuses
  # (64, and says why); bash 3.2 resets it in the command substitution, so the
  # failure itself is seen (1). Either way: no number.
  body='if x="$(cpu_ms "$T/out" midfail)"; then echo "measured:$x"; else echo "refused:$?"; fi
        y="$(cpu_ms "$T/out" midfail)" || echo "refused:$?"'
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" "$body"
    [ "$status" -eq 0 ]
    [ "${#lines[@]}" -eq 2 ]
    [[ "${lines[0]}" == refused:* ]] && [[ "${lines[1]}" == refused:* ]] || { echo "${sh}: ${output}"; false; }
    if [ "${lines[0]}" = refused:64 ]; then
      [[ "$stderr" == *"cpu_ms: called where errexit is ignored"* ]]
    else
      [ "${lines[0]}" = refused:1 ]
    fi
  done
}

@test "cpu_ms called plainly: measured, refused, or failing for want of a scratch file or a writable <out>, it leaves the caller's errexit and ERR trap as they were" {
  local sh
  for sh in "${SHELLS[@]}"; do
    # Measured.
    in_shell "$sh" 'cpu_ms "$T/out" lin 10 >"$T/ms"; state'
    [ "$status" -eq 0 ] || { echo "${sh}: exit ${status}: ${stderr}"; false; }
    [ "$output" = "$STATE_OK" ] || { echo "${sh}: measured: ${output}"; false; }
    [[ "$(cat "$T/ms")" =~ ^[0-9]+$ ]]
    # Refused: a direct `if cpu_ms` is an ignoring context on every bash.
    in_shell "$sh" 'if cpu_ms "$T/out" midfail; then echo measured; else echo "refused:$?"; fi; state'
    [ "$status" -eq 0 ] || { echo "${sh}: exit ${status}: ${stderr}"; false; }
    [ "${lines[0]}" = refused:64 ] || { echo "${sh}: ${output}"; false; }
    [ "${lines[1]}" = "$STATE_OK" ] || { echo "${sh}: refused: ${output}"; false; }
    [ "${#lines[@]}" -eq 2 ]
    # No scratch file, and no writable <out>: cpu_ms returns 70, so the
    # caller's restored ERR trap fires and its restored errexit ends the shell
    # -- the EXIT trap reports the state, and the line after never runs.
    in_shell "$sh" 'trap state EXIT; BATS_TEST_TMPDIR=/nonexistent/cpu-time cpu_ms "$T/out" lin 10; echo not-reached'
    [ "$status" -eq 70 ] || { echo "${sh}: scratch: exit ${status}: ${output}"; false; }
    [ "${lines[0]}" = ERR-fired ] && [ "${lines[1]}" = "$STATE_OK" ] && [ "${#lines[@]}" -eq 2 ] || { echo "${sh}: scratch: ${output}"; false; }
    [[ "$stderr" == *"cpu_ms: could not create a scratch file under /nonexistent/cpu-time: a measurement failure, not the command's"* ]]
    in_shell "$sh" 'trap state EXIT; cpu_ms /nonexistent/cpu-time/out lin 10; echo not-reached'
    [ "$status" -eq 70 ] || { echo "${sh}: out: exit ${status}: ${output}"; false; }
    [ "${lines[0]}" = ERR-fired ] && [ "${lines[1]}" = "$STATE_OK" ] && [ "${#lines[@]}" -eq 2 ] || { echo "${sh}: out: ${output}"; false; }
    [[ "$stderr" == *"cpu_ms: could not write the command's output to '/nonexistent/cpu-time/out': a measurement failure, not the command's"* ]]
    [[ "$stderr" != *"exited"* ]]
  done
}

@test "cpu_ms: the caller's DEBUG trap (bats's tracing) does not run inside the measured subject, and stays the caller's" {
  local sh
  for sh in "${SHELLS[@]}"; do
    rm -f "$T/traced"
    in_shell "$sh" 'trap '\''case "$BASH_COMMAND" in ": step"*) echo "$BASH_COMMAND" >>"$T/traced" ;; esac'\'' DEBUG
      many() { : step1; : step2; : step3; }
      cpu_ms "$T/out" many >/dev/null
      cpu_ms "$T/out" eval ": step4; : step5" >/dev/null
      [ ! -e "$T/traced" ] && echo "subject untraced"
      many
      [ "$(grep -c . "$T/traced")" -eq 3 ] && echo "trap live in the caller"'
    [ "$status" -eq 0 ] || { echo "${sh}: exit ${status}: ${stderr}"; false; }
    [ "$output" = "subject untraced
trap live in the caller" ] || { echo "${sh}: ${output}"; cat "$T/traced" 2>/dev/null || true; false; }
  done
}

@test "cpu_ms: a failure to write the times output is a measurement failure (70), not the subject's" {
  local sh
  for sh in "${SHELLS[@]}"; do
    # The times step itself fails, as a write to a full or vanished scratch
    # file would.
    in_shell "$sh" 'times() { return 1; }; cpu_ms "$T/out" cheap'
    [ "$status" -eq 70 ] || { echo "${sh}: exit ${status}: ${stderr}"; false; }
    [ "$output" = ERR-fired ]
    [[ "$stderr" == *"cpu_ms: could not record or read the times output for 'cheap'"*"a measurement failure, not the command's"* ]]
    [[ "$stderr" != *"exited"* ]]
  done
}

@test "cpu_ms: times output it cannot read is exit 70, never a number" {
  local sh body
  for body in 'times() { echo garbage; }; cpu_ms "$T/out" cheap' \
              'times() { printf "0m0.010s 0m0.000s\n0m0.020s\n"; }; cpu_ms "$T/out" cheap' \
              'times() { :; }; cpu_ms "$T/out" cheap'; do
    for sh in "${SHELLS[@]}"; do
      in_shell "$sh" "$body"
      [ "$status" -eq 70 ] || { echo "${sh}: ${body}: exit ${status}, output ${output}"; false; }
      [ "$output" = ERR-fired ]
      [[ "$stderr" == *"cpu_ms: could not record or read the times output for 'cheap'"* ]]
    done
  done
}

@test "cpu_ms: a decimal-comma times output, minutes, and fields whose sum needs the rounding are read right" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'times() { printf "0m1,000s 0m0,500s\n0m0,250s 0m0,125s\n"; }; cpu_ms "$T/out" cheap'
    [ "$status" -eq 0 ]; [ "$output" = 1875 ]
    in_shell "$sh" 'times() { printf "1m1.000s 0m0.500s\n0m0.000s 0m0.123s\n"; }; cpu_ms "$T/out" cheap'
    [ "$status" -eq 0 ]; [ "$output" = 61623 ]
    # 0.656 + 0.505 + 0.606 + 0.089 is 1.8559999... in binary floating point:
    # without the + 0.5 it would read 1855.
    in_shell "$sh" 'times() { printf "0m0.656s 0m0.505s\n0m0.606s 0m0.089s\n"; }; cpu_ms "$T/out" cheap'
    [ "$status" -eq 0 ]; [ "$output" = 1856 ] || { echo "${sh}: ${output}"; false; }
  done
}

@test "cpu_ms_try: a failure lands in its variables, it returns 0, and the caller's errexit and ERR trap are back" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'trap "echo trapped" ERR
      cpu_ms_try m r "$T/out" fail7; echo "fail7: m=[$m] r=$r"
      cpu_ms_try m r "$T/out" midfail; echo "midfail: m=[$m] r=$r"
      cpu_ms_try m r "$T/out" lin 1000000; [[ "$m" =~ ^[0-9]+$ ]] && echo "lin: r=$r"
      case "$-" in *e*) echo "errexit on" ;; esac
      trap -p ERR'
    [ "$status" -eq 0 ] || { echo "${sh}: exit ${status}: ${output}"; false; }
    [ "${lines[0]}" = "fail7: m=[] r=7" ]
    [ "${lines[1]}" = "midfail: m=[] r=1" ]
    [ "${lines[2]}" = "lin: r=0" ]
    [ "${lines[3]}" = "errexit on" ]
    [ "${lines[4]}" = "trap -- 'echo trapped' ERR" ]
    [ "${#lines[@]}" -eq 5 ]
  done
}

# lin 3,000,000 costs ~135 ms of CPU on macOS awk: over 10x the 10 ms floor,
# so a 3x faster awk still clears it with a 3x margin.
@test "scales_linearly: a linear subject passes, and the deciding try's numbers are left for a ceiling" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'scales_linearly lin lin 3000000 6000000; echo "${SCALES_LINEARLY_HALF_MS} ${SCALES_LINEARLY_FULL_MS}"'
    [ "$status" -eq 0 ] || { echo "${sh}: ${output}"; false; }
    [[ "$output" =~ ^[0-9]+\ [0-9]+$ ]]
  done
}

@test "scales_linearly: a quadratic subject fails as superlinear" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'scales_linearly quad quad 1000 2000'
    [ "$status" -eq 1 ] || { echo "${sh}: exit ${status}: ${output}"; false; }
    [[ "${lines[0]}" == "quad: CPU time grew "*" ms when the input doubled: superlinear" ]]
  done
}

@test "scales_linearly: a superlinear try outranks a later try under the floor -- the failure says superlinear" {
  local sh
  for sh in "${SHELLS[@]}"; do
    rm -f "$T/flip"
    # Called plainly (a condition would be refused); the EXIT trap reads the
    # numbers it leaves.
    in_shell "$sh" 'trap '\''echo "half=${SCALES_LINEARLY_HALF_MS}"'\'' EXIT; scales_linearly flip flip 1500 3000'
    [ "$status" -eq 1 ] || { echo "${sh}: exit ${status}: ${output}"; false; }
    # Six calls: two quadratic tries, then the free one.
    [ "$(cat "$T/flip")" -eq 6 ] || { echo "${sh}: $(cat "$T/flip") calls: ${output}"; false; }
    [[ "${lines[0]}" == "flip: CPU time grew "*" ms when the input doubled: superlinear" ]] || { echo "${sh}: ${output}"; false; }
    [ "${lines[1]}" = ERR-fired ]
    [[ "${lines[2]}" =~ ^half=[0-9]+$ ]]
    # The numbers left are the superlinear try's, not the free try's.
    [ "${lines[2]#half=}" -ge 10 ]
  done
}

@test "scales_linearly: a subject that fails on the half or the full input fails it, naming which input" {
  local sh tail="-- cpu_ms's message on stderr says whether"
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'scales_linearly fs failsmall 3000000 6000000'
    [ "$status" -eq 1 ]
    [ "${lines[0]}" = "fs: failsmall was not measured on the half input (exit 4) ${tail} failsmall or the measurement failed" ]
    [[ "$stderr" == *"cpu_ms: 'failsmall 3000000' (with 1 argument(s)) exited 4"* ]]
    in_shell "$sh" 'scales_linearly fb failbig 3000000 6000000'
    [ "$status" -eq 1 ]
    [ "${lines[0]}" = "fb: failbig was not measured on the full input (exit 3) ${tail} failbig or the measurement failed" ]
    in_shell "$sh" 'scales_linearly mf midfail 1 2'
    [ "$status" -eq 1 ]
    [ "${lines[0]}" = "mf: midfail was not measured on the half input (exit 1) ${tail} midfail or the measurement failed" ]
  done
}

@test "scales_linearly: a measurement failure is never reported as the subject failing" {
  local sh
  for sh in "${SHELLS[@]}"; do
    # No scratch file: cpu_ms's 70 is the measurement's, and lin is fine.
    in_shell "$sh" 'BATS_TEST_TMPDIR=/nonexistent/cpu-time scales_linearly lin lin 3000000 6000000'
    [ "$status" -eq 1 ] || { echo "${sh}: exit ${status}: ${output}"; false; }
    [[ "${lines[0]}" == "lin: lin was not measured on the half input (exit 70) "* ]] || { echo "${sh}: ${output}"; false; }
    [[ "${lines[0]}" != *"lin failed"* ]]
    [[ "$stderr" == *"cpu_ms: could not create a scratch file under /nonexistent/cpu-time: a measurement failure, not the command's"* ]]
    [[ "$stderr" != *"exited"* ]]
  done
}

@test "scales_linearly: a half run under the floor is retried, and one that stays under it fails -- never a linear result" {
  local sh
  for sh in "${SHELLS[@]}"; do
    rm -f "$T/late-first"
    in_shell "$sh" 'scales_linearly late late 3000000 6000000'
    [ "$status" -eq 0 ] || { echo "${sh}: the retry did not happen: ${output}"; false; }
    [ -e "$T/late-first" ]
    in_shell "$sh" 'scales_linearly cheap cheap x xx'
    [ "$status" -eq 1 ]
    [[ "${lines[0]}" == "cheap: the half input cost "*" ms CPU, under the 10 ms floor, on all three tries: too little to measure a ratio, not a linear result -- raise the input size" ]]
  done
}

@test "scales_linearly: where errexit is ignored (under run, an if condition, either side of ||) it refuses, naming the calling context, not the subject" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'scales_linearly lin lin 3000000 6000000 || echo "rc=$?"
      if scales_linearly lin lin 3000000 6000000; then echo passed; else echo "rc=$?"; fi'
    [ "$status" -eq 0 ] || { echo "${sh}: exit ${status}: ${output}"; false; }
    [ "${#lines[@]}" -eq 4 ] || { echo "${sh}: ${output}"; false; }
    [ "${lines[0]}" = "lin: scales_linearly was called where errexit is ignored (under bats's run, in an if/while condition, on either side of && or ||, after !): lin cannot be measured there. Call it plainly" ]
    [ "${lines[1]}" = rc=64 ]
    [ "${lines[2]}" = "${lines[0]}" ]
    [ "${lines[3]}" = rc=64 ]
    [[ "$stderr" != *"failed on the half input"* ]]
  done
}
