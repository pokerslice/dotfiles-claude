#!/usr/bin/env bats
# tests/harness/cpu-time.bats — AB#878
#
# The contract of tests/lib/cpu-time.bash, the CPU-time helper the cost bounds
# in requirement-adoption, governance-profile, mock-board-vocabulary,
# feedback-port and ab-822-retro-mechanisms rely on. Its safety property is
# that it fails LOUDLY: a subject that dies early is fast, and a helper that
# measured it would pass a cost bound for the wrong reason. Pinned here:
#   - cpu_ms measures a working subject and leaves its stdout in <out>;
#   - a failing subject -- its last step OR a step in the middle of a function
#     -- returns its own status, is named on stderr, and prints no number;
#   - cpu_ms refuses (never measures) where errexit is ignored and the middle
#     step's failure would go unseen;
#   - `times` output it cannot read is exit 70; a decimal-comma locale's
#     output is read right;
#   - cpu_ms_try reports a failure in its variables, returns 0, and leaves the
#     caller's errexit and ERR trap as they were;
#   - scales_linearly passes a linear subject, fails a quadratic one
#     ("superlinear") and a subject that fails on either input, retries a half
#     run under the floor, and fails one that stays under it.
#
# No Requirement: test tooling (no @verifies). Every case runs in a fresh bash
# under `set -eE`, the way bats runs a test body -- under every bash on the
# host (the PATH bash, and macOS's /bin/bash 3.2 when it differs), because
# bash 3.2 and 5 treat errexit in subshells differently. Small awk loops keep
# the file to a few seconds.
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
# Fails on any input over 1,500,000 / under 1,500,000.
failbig() { [ "$1" -lt 1500000 ] || return 3; lin "$1"; }
failsmall() { [ "$1" -ge 1500000 ] || return 4; lin "$1"; }
# Free on its first call ever (a builtin only), linear after: the first try's
# half run is under the floor, the second try's is not.
late() { if [ ! -e "$T/late-first" ]; then : >"$T/late-first"; return 0; fi; lin "$1"; }
cheap() { :; }
SUBJ
  SHELLS=(bash)
  if [ -x /bin/bash ] && [ "$(/bin/bash -c 'echo "$BASH_VERSION"')" != "$(bash -c 'echo "$BASH_VERSION"')" ]; then
    SHELLS+=(/bin/bash)
  fi
}

# in_shell <bash> <body> — <body> in a fresh <bash> under `set -eE`, with the
# helper and the subjects loaded, evaluated at top level (not in a condition);
# bats's run collects status, output and stderr. A fresh process, so the ||
# context `run` calls its command in does not reach the body.
in_shell() {
  run --separate-stderr env T="$T" "$1" -c 'set -eE; . "$1"; . "$2"; eval "$3"' _ "$LIB" "$SUBJECTS" "$2" 3>&-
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
    [ -z "$output" ] || { echo "${sh}: printed ${output}"; false; }
    [[ "$stderr" == *"cpu_ms: 'fail7 an-arg' (with 1 argument(s)) exited 7; a failed run is not measured"* ]]
  done
}

@test "cpu_ms: a step failing in the MIDDLE of a function subject fails the measurement -- never a cheap success" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'cpu_ms "$T/out" midfail'
    [ "$status" -eq 1 ] || { echo "${sh}: exit ${status}, output ${output}"; false; }
    [ -z "$output" ]
    [[ "$stderr" == *"cpu_ms: 'midfail' (with 0 argument(s)) exited 1"* ]]
    # The step after the failure never ran.
    [ ! -s "$T/out" ]
  done
}

@test "cpu_ms: where errexit is ignored (an if condition, the left of ||) it never measures a subject whose middle step fails" {
  local sh body
  # bash 5 carries the ignored errexit into the subshell, so cpu_ms refuses
  # (64, and says why); bash 3.2 does not, so the failure itself is seen (1).
  # Either way: no number.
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

@test "cpu_ms: times output it cannot read is exit 70, never a number" {
  local sh body
  for body in 'times() { echo garbage; }; cpu_ms "$T/out" cheap' \
              'times() { printf "0m0.010s 0m0.000s\n0m0.020s\n"; }; cpu_ms "$T/out" cheap' \
              'times() { :; }; cpu_ms "$T/out" cheap'; do
    for sh in "${SHELLS[@]}"; do
      in_shell "$sh" "$body"
      [ "$status" -eq 70 ] || { echo "${sh}: ${body}: exit ${status}, output ${output}"; false; }
      [ -z "$output" ]
      [[ "$stderr" == *"cpu_ms: could not read the times output for 'cheap'"* ]]
    done
  done
}

@test "cpu_ms: a decimal-comma times output, and minutes, are read right" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'times() { printf "0m1,000s 0m0,500s\n0m0,250s 0m0,125s\n"; }; cpu_ms "$T/out" cheap'
    [ "$status" -eq 0 ]; [ "$output" = 1875 ]
    in_shell "$sh" 'times() { printf "1m1.000s 0m0.500s\n0m0.000s 0m0.123s\n"; }; cpu_ms "$T/out" cheap'
    [ "$status" -eq 0 ]; [ "$output" = 61623 ]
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

@test "scales_linearly: a linear subject passes, and the deciding try's numbers are left for a ceiling" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'scales_linearly lin lin 1000000 2000000; echo "${SCALES_LINEARLY_HALF_MS} ${SCALES_LINEARLY_FULL_MS}"'
    [ "$status" -eq 0 ] || { echo "${sh}: ${output}"; false; }
    [[ "$output" =~ ^[0-9]+\ [0-9]+$ ]]
  done
}

@test "scales_linearly: a quadratic subject fails as superlinear" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'scales_linearly quad quad 1000 2000'
    [ "$status" -eq 1 ] || { echo "${sh}: exit ${status}: ${output}"; false; }
    [[ "$output" == "quad: CPU time grew "*" ms when the input doubled: superlinear" ]]
  done
}

@test "scales_linearly: a subject that fails on the half or the full input fails it, naming which" {
  local sh
  for sh in "${SHELLS[@]}"; do
    in_shell "$sh" 'scales_linearly fs failsmall 1000000 2000000'
    [ "$status" -eq 1 ]
    [ "$output" = "fs: failsmall failed on the half input (exit 4)" ]
    [[ "$stderr" == *"cpu_ms: 'failsmall 1000000' (with 1 argument(s)) exited 4"* ]]
    in_shell "$sh" 'scales_linearly fb failbig 1000000 2000000'
    [ "$status" -eq 1 ]
    [ "$output" = "fb: failbig failed on the full input (exit 3)" ]
    in_shell "$sh" 'scales_linearly mf midfail 1 2'
    [ "$status" -eq 1 ]
    [ "$output" = "mf: midfail failed on the half input (exit 1)" ]
  done
}

@test "scales_linearly: a half run under the floor is retried, and one that stays under it fails -- never a linear result" {
  local sh
  for sh in "${SHELLS[@]}"; do
    rm -f "$T/late-first"
    in_shell "$sh" 'scales_linearly late late 1000000 2000000'
    [ "$status" -eq 0 ] || { echo "${sh}: the retry did not happen: ${output}"; false; }
    [ -e "$T/late-first" ]
    in_shell "$sh" 'scales_linearly cheap cheap x xx'
    [ "$status" -eq 1 ]
    [[ "$output" == "cheap: the half input cost "*" ms CPU, under the 10 ms floor, on the last of three tries: too little to measure a ratio, not a linear result -- raise the input size" ]]
  done
}
