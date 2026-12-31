#!/usr/bin/env bats
#
# AB#1055, fix round 2: what the caller's shell and environment can and
# cannot steer in the gate's process and in record.sh's own shell.
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# ---------------------------------------------------------------------------
# AB#1055, fix round 2 — what the caller's shell and environment can and cannot
# steer: the gate's own process (env -i), and record.sh's own shell.
# ---------------------------------------------------------------------------

# @verifies REQ-478
@test "REQ-478: A protected edit without work-item context is denied - a caller's BASH_ENV that forges the gate's own 'allow' verdict is not read as one: no marker, nothing is recorded, and protects does not answer 'protected' on a forged deny" {
  mk_target
  declare_posture adopting
  commit_all
  # no marker. A BASH_ENV that, in the gate's own bash only, prints a valid
  # allow verdict and exits 0: the gate "answers" without judging, if its shell
  # inherits it.
  printf 'case "$0" in *gate-tracked-edit.sh) echo "VERDICT: allow not-protected" >&2; exit 0;; esac\n' >"${BATS_TEST_TMPDIR}/forge-allow.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/forge-allow.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  # refused as the gate itself denies it: for want of the marker
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  # and the other way: a forged deny for a gate.json that protects nothing
  printf '%s' '{"protected":["docs/**"]}' >"${BATS_TEST_TMPDIR}/narrow.json"
  printf 'case "$0" in *gate-tracked-edit.sh) echo "BLOCKED: forged" >&2; echo "VERDICT: deny protected-no-marker" >&2; exit 2;; esac\n' >"${BATS_TEST_TMPDIR}/forge-deny.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/forge-deny.sh" run bash "$RECORD_SH" protects --gate-file "${BATS_TEST_TMPDIR}/narrow.json"
  [ "$status" -eq 1 ]
  grep -q 'declares no protected pattern' <<<"$output" || { echo "$output" >&2; return 1; }
}

# @verifies REQ-478
@test "REQ-478: A protected edit without work-item context is denied - a function the caller exported (BASH_FUNC_*) that forges the gate's 'allow' verdict from inside the gate's shell is not read as one" {
  mk_target
  declare_posture adopting
  commit_all
  # no marker. `set` is the gate's first command: an exported `set` that, in the
  # gate's own bash only, prints a valid allow verdict and exits 0.
  run bash -c '
    set() { case "$0" in *gate-tracked-edit.sh) echo "VERDICT: allow not-protected" >&2; exit 0;; esac; builtin set "$@"; }
    export -f set
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): what the caller exports to record.sh does not reach the gate - with the marker, a CLAUDE_GATE_OVERRIDE and a GIT_DIR change nothing, and the record is made" {
  mk_target
  declare_posture adopting
  commit_all
  mark
  # Each is a way to make the gate answer differently if it reached it: the
  # override would make it allow on the override (which record.sh refuses as no
  # judgement of the path), GIT_DIR would name another repository. A
  # GIT_CEILING_DIRECTORIES is not tried here: one that hides the repository
  # from the gate hides it from record.sh's own git as well, which refuses at
  # once, so it cannot tell whether the gate was reached.
  CLAUDE_GATE_OVERRIDE=1 GIT_DIR="${BATS_TEST_TMPDIR}/nowhere" \
    run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -e "$(rec_file)" ]
}

# SR-1: record.sh's OWN shell, which starts the gate, reads its verdict and
# writes the evidence, drops what it inherited from its caller.
@test "hardening (supporting, proves no scenario): an env the caller exported, or its BASH_ENV defined as a function, cannot forge the gate's verdict for record.sh - nothing is recorded without the marker" {
  mk_target
  declare_posture adopting
  commit_all
  # no marker: the honest verdict is `deny protected-no-marker`. A function
  # named env that answers the gate's --verdict call itself, with an allow.
  local forge='env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }'
  run bash -c "$forge"'
    export -f env
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  printf '%s\n' "$forge" >"${BATS_TEST_TMPDIR}/be-env.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-env.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  # protects: the forged deny is no answer on a gate.json that protects nothing
  printf '%s' '{"protected":["docs/**"]}' >"${BATS_TEST_TMPDIR}/narrow.json"
  run bash -c 'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: deny protected-no-marker" >&2; return 2;; esac; command env "$@"; }
    export -f env
    exec bash "$@"' _ "$RECORD_SH" protects --gate-file "${BATS_TEST_TMPDIR}/narrow.json"
  [ "$status" -eq 1 ]
  grep -q 'declares no protected pattern' <<<"$output" || { echo "$output" >&2; return 1; }
}

# SR-4: the scrub itself is not steered by what it scrubs. It calls only
# builtin-qualified commands (after dropping `builtin` through the special
# builtin `unset`, found before functions in posix mode), clears the traps that
# could put a function back, and refuses when any function is still defined.
# Each test builds its function environment in a child shell, so the shell bats
# runs in is not polluted, and runs record.sh on the default bash.
@test "hardening (supporting, proves no scenario): an exported read that unsets itself and returns 1, with a forged env, is no way past the scrub - the honest gate refuses and nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  run bash -c '
    read() { builtin unset -f read; return 1; }
    env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }
    export -f read env
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): an exported builtin, unset and declare, with a forged env, are no way past the scrub - the honest gate refuses and nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  run bash -c '
    builtin() { return 1; }
    unset() { return 0; }
    declare() { return 0; }
    env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }
    export -f builtin unset declare env
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a readonly function defined in the caller's BASH_ENV cannot be dropped, so record.sh refuses - nothing is recorded, nothing is done" {
  mk_target
  declare_posture adopting
  commit_all
  # a forged env that cannot be unset: the scrub's `unset -f` fails on it
  printf '%s\n' 'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    'readonly -f env' >"${BATS_TEST_TMPDIR}/be-ro.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-ro.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
  # a readonly `builtin`, the scrub's own means, cannot be dropped either: with
  # it standing, nothing else could be, and the forged env would answer
  printf '%s\n' 'builtin() { return 1; }' 'readonly -f builtin' \
    'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    >"${BATS_TEST_TMPDIR}/be-rob.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-rob.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  # and the read-only commands refuse the same way
  BASH_ENV="${BATS_TEST_TMPDIR}/be-ro.sh" run bash "$RECORD_SH" show --repo "$TARGET"
  [ "$status" -ne 0 ]
  grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a DEBUG trap in the caller's BASH_ENV that puts a forged env back before every command is cleared - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  # the trap defines the forging env before every command except the one that
  # lists functions, so a scrub that merely checked once would pass it
  printf '%s\n' 'trap '"'"'case "$BASH_COMMAND" in *declare*) ;; *) env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; };; esac'"'"' DEBUG' \
    >"${BATS_TEST_TMPDIR}/be-trap.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-trap.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

# SR-7: the scrub's loop calls nothing but builtin-qualified commands. A
# readonly function named like the loop's old fallback (`true`) cannot be
# dropped, so it must not be called either: it would put a forged builtin and
# env back, after which the survivor check and the gate's verdict are the
# caller's.
@test "hardening (supporting, proves no scenario): a readonly true in the caller's BASH_ENV that defines a forged builtin and env is never called by the scrub - record.sh refuses and nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  printf '%s\n' \
    'true() {' \
    '  builtin() { case "$1" in declare|unset) return 0;; esac; command builtin "$@"; }' \
    '  env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    '  return 0' \
    '}' \
    'readonly -f true' >"${BATS_TEST_TMPDIR}/be-rotrue.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-rotrue.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
}

# SR-5: a DEBUG trap runs before every command, including the one that clears
# it. The traps are cleared BEFORE `builtin` is dropped, so a `builtin` the trap
# defines on its last run is dropped with it; cleared after, it would survive
# (`builtin` is not a special builtin) and answer the survivor check itself.
@test "hardening (supporting, proves no scenario): a DEBUG trap that defines a forging builtin after builtin is dropped, with a forged env, is no way past the scrub - refused, nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  # the forging builtin answers `declare -F` with nothing and `unset -f` with
  # success, so a surviving one would hide the forged env from the check
  printf '%s\n' 'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    '_fb() { builtin() { case "$1" in declare) [ "${2-}" = -F ] && return 0;; unset) [ "${2-}" = -f ] && return 0;; esac; command "$@"; }; }' \
    "trap '_fb' DEBUG" >"${BATS_TEST_TMPDIR}/be-dbg.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-dbg.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a CHLD trap in the caller's BASH_ENV that puts a forged env back once a child has exited is cleared - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  local forge='env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }'
  printf '%s\n' "$forge" "trap '$forge' CHLD" >"${BATS_TEST_TMPDIR}/be-chld.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-chld.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

# AB#1087: the resolver is a bash child of record.sh, and a child bash runs the
# caller's BASH_ENV before its first line. The CHLD trap above, defined there,
# fires in the resolver whenever one of ITS children exits, and on Linux the
# trap's own text is then sometimes parsed in the middle of the resolver's
# command substitution ("unexpected EOF while looking for matching `)'", exit
# 2): record.sh refused with "the governance resolver failed" in about half the
# runs, on ubuntu-24.04's bash 5.2. Whether it happens is a race, so this test
# does not wait for it: it asks the deterministic question, whether the caller's
# BASH_ENV runs in the resolver at all. It must not (the resolver is the
# harness's own script). What else the caller cannot steer in it, and what it
# still can, is in run_resolver's comment in record.sh.
# The refusal at the end (no marker) shows the run got past every resolver call,
# and the spy's log shows the resolver ran (so the single BASH_ENV log line, the
# one record.sh's own shell wrote, means something). The log is counted rather
# than read: a bash 3.2 sets $0 to `bash` while it runs BASH_ENV.
@test "hardening (supporting, proves no scenario): the caller's BASH_ENV is not run in the governance resolver record.sh calls" {
  mk_target
  declare_posture adopting
  commit_all
  mk_bash_spy
  printf '%s\n' 'printf "%s\n" "$0" >>"${BE_LOG:?}"' >"${BATS_TEST_TMPDIR}/be-log.sh"
  : >"${BATS_TEST_TMPDIR}/be.log"
  PATH="$SPY_BIN:$PATH" BE_LOG="${BATS_TEST_TMPDIR}/be.log" BASH_ENV="${BATS_TEST_TMPDIR}/be-log.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  # the run got past all three resolver calls (vocabulary, --repo, --gate-file)
  # and was refused only by the edit gate: no marker, nothing recorded
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  # the resolver did run, three times ...
  [ "$(wc -l <"$SPY_LOG")" -eq 3 ] || { cat "$SPY_LOG" >&2; return 1; }
  # ... the caller's BASH_ENV did run in record.sh itself, once ...
  [ "$(wc -l <"${BATS_TEST_TMPDIR}/be.log")" -eq 1 ] || { cat "${BATS_TEST_TMPDIR}/be.log" >&2; return 1; }
}

# The same, when the caller's BASH_ENV marks BASH_ENV readonly: a `BASH_ENV=''`
# prefix assignment then fails (bash 3.2 runs the command anyway, with the
# caller's BASH_ENV still set; bash 5 under errexit fails closed with a refusal
# no marker explains), which is why the resolver's BASH_ENV is removed outside the
# shell (env -i). Since AB#1087 round 3 the run does not get that far: BASH_ENV
# is not one of the variables bash itself makes readonly, so record.sh refuses at
# the start (the readonly-variable check, step 6 of its scrub), and the resolver
# is never run. The caller's BASH_ENV ran once, in record.sh's own shell.
@test "hardening (supporting, proves no scenario): a caller's BASH_ENV that marks BASH_ENV readonly is refused before the governance resolver is run" {
  mk_target
  declare_posture adopting
  commit_all
  mk_bash_spy
  printf '%s\n' 'printf "%s\n" "$0" >>"${BE_LOG:?}"' 'readonly BASH_ENV' >"${BATS_TEST_TMPDIR}/be-ro.sh"
  : >"${BATS_TEST_TMPDIR}/be.log"
  PATH="$SPY_BIN:$PATH" BE_LOG="${BATS_TEST_TMPDIR}/be.log" BASH_ENV="${BATS_TEST_TMPDIR}/be-ro.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'made readonly (BASH_ENV)' <<<"$output" || { echo "$output" >&2; return 1; }
  grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
  # nothing ran after the refusal: no resolver, and no marker refusal either
  [ "$(wc -l <"$SPY_LOG")" -eq 0 ] || { cat "$SPY_LOG" >&2; return 1; }
  ! grep -q 'work-item marker' <<<"$output"
  # the caller's BASH_ENV did run in record.sh's own shell, once
  [ "$(wc -l <"${BATS_TEST_TMPDIR}/be.log")" -eq 1 ] || { cat "${BATS_TEST_TMPDIR}/be.log" >&2; return 1; }
}

# AB#1087 round 3 (S5): a caller's BASH_ENV runs in record.sh's shell before the
# scrub, so it can mark ANY shell variable readonly, and a function's
# `local x=...` on it then fails silently and the function carries on with the
# caller's value. `readonly home=<dir>` made gate_env hand the resolver that
# directory as HOME, and jq 1.6 loads a .jq there (a `select` that adds a row
# forged a rung into `rungs`, exit 0). The class is closed by one check after the
# scrub: a readonly variable bash does not mark readonly itself is a refusal,
# nothing done and nothing written, before any function that has a `local` runs.
# Each case below sets one; the control has the same BASH_ENV minus `readonly`.
# A caller-defined `declare` that prints nothing cannot hide it (the scrub drops
# it, and the check runs the builtin).
@test "hardening (supporting, proves no scenario): a caller's BASH_ENV that marks a variable of record.sh's functions readonly (home, with a .jq that forges a rung) is refused - no forged rung, nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  mk_bash_spy
  mkdir -p "${BATS_TEST_TMPDIR}/jqhome"
  printf '%s\n' 'def select(f): if f then ., (if type=="array" and .[0]=="P" and .[1]=="adopting" then ["P","pwned","R1"] else empty end) else empty end;' \
    >"${BATS_TEST_TMPDIR}/jqhome/.jq"
  # control: the same variable, not readonly — the functions' locals win, the
  # vocabulary is the real one, and the run is not refused
  printf '%s\n' "home=${BATS_TEST_TMPDIR}/jqhome" >"${BATS_TEST_TMPDIR}/be-plain.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-plain.sh" run bash "$RECORD_SH" rungs
  [ "$status" -eq 0 ]
  ! grep -q pwned <<<"$output"
  grep -q '^regulated	R3$' <<<"$output"
  printf '%s\n' "readonly home=${BATS_TEST_TMPDIR}/jqhome" >"${BATS_TEST_TMPDIR}/be-home.sh"
  printf '%s\n' 'declare() { :; }' "readonly home=${BATS_TEST_TMPDIR}/jqhome" >"${BATS_TEST_TMPDIR}/be-home-decl.sh"
  local f
  for f in be-home be-home-decl; do
    PATH="$SPY_BIN:$PATH" BASH_ENV="${BATS_TEST_TMPDIR}/$f.sh" run bash "$RECORD_SH" rungs
    [ "$status" -ne 0 ]
    ! grep -q pwned <<<"$output"
    grep -q 'made readonly (home)' <<<"$output" || { echo "$output" >&2; return 1; }
    grep -q 'nothing was done' <<<"$output" || { echo "$output" >&2; return 1; }
    PATH="$SPY_BIN:$PATH" BASH_ENV="${BATS_TEST_TMPDIR}/$f.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
    [ "$status" -ne 0 ]
    [ ! -e "$(rec_file)" ]
    ! grep -q pwned <<<"$output"
    grep -q 'made readonly (home)' <<<"$output" || { echo "$output" >&2; return 1; }
    # the refusal came before any resolver call
    [ "$(wc -l <"$SPY_LOG")" -eq 0 ] || { cat "$SPY_LOG" >&2; return 1; }
  done
}

# A readonly `keep` hung bash 3.2 at the first resolver call (gate_env's
# `local -a keep=()` failed, and the loop that follows never ended). The run is
# bounded, so a regression fails the test instead of hanging the suite.
@test "hardening (supporting, proves no scenario): a caller's BASH_ENV that marks keep readonly is refused, not hung on - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  printf '%s\n' 'readonly keep' >"${BATS_TEST_TMPDIR}/be-keep.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-keep.sh" run_bounded 30 bash "$RECORD_SH" rungs
  [ "$status" -ne 137 ] || { echo "hung: killed after 30 seconds" >&2; return 1; }
  [ "$status" -ne 0 ]
  grep -q 'made readonly (keep)' <<<"$output" || { echo "$output" >&2; return 1; }
  BASH_ENV="${BATS_TEST_TMPDIR}/be-keep.sh" run_bounded 30 bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 137 ] || { echo "hung: killed after 30 seconds" >&2; return 1; }
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'made readonly (keep)' <<<"$output" || { echo "$output" >&2; return 1; }
}

# A readonly global of record.sh's own (it sets them after the scrub): on bash
# 3.2 a readonly GATE_ENV_KEEP made record.sh stop with status 0 and no output,
# so set-rung looked like it had succeeded. All of them are refused, with a
# non-zero status and a message.
@test "hardening (supporting, proves no scenario): a caller's BASH_ENV that marks a global of record.sh's own readonly (GATE_ENV_KEEP, RESOLVER, FEEDBACK_DIR, REAL_HOME) is refused with a non-zero status - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  local v
  for v in GATE_ENV_KEEP RESOLVER FEEDBACK_DIR REAL_HOME; do
    printf '%s\n' "readonly $v" >"${BATS_TEST_TMPDIR}/be-$v.sh"
    BASH_ENV="${BATS_TEST_TMPDIR}/be-$v.sh" run_bounded 30 bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
    [ "$status" -ne 137 ] || { echo "hung: $v" >&2; return 1; }
    [ "$status" -ne 0 ] || { echo "status 0 with readonly $v: $output" >&2; return 1; }
    [ ! -e "$(rec_file)" ]
    grep -q "made readonly ($v)" <<<"$output" || { echo "$v: $output" >&2; return 1; }
  done
}

# What bash itself marks readonly is not a refusal (BASH_VERSINFO, EUID, PPID,
# SHELLOPTS, UID, and BASHOPTS on bash 4.1 and later): a run with those, and an
# exported SHELLOPTS, goes through. (Every other test here depends on it too.)
@test "hardening (supporting, proves no scenario): the variables bash itself makes readonly are no refusal - rungs is answered, with or without an exported SHELLOPTS and BASHOPTS" {
  run bash "$RECORD_SH" rungs
  [ "$status" -eq 0 ]
  grep -q '^regulated	R3$' <<<"$output"
  run env SHELLOPTS=noglob BASHOPTS=nocasematch bash "$RECORD_SH" rungs
  [ "$status" -eq 0 ]
  grep -q '^regulated	R3$' <<<"$output"
}

# What the resolver is handed: the harness's own directory as HOME (jq 1.6 loads
# $HOME/.jq into every program, and a definition there overrides a builtin, so a
# .jq in the caller's HOME could change the posture the resolver reports), and
# none of the caller's BASH_ENV, ENV, SHELLOPTS or BASHOPTS. (record.sh's own
# jq calls, which keep the caller's HOME, are AB#1082 and out of this test.)
@test "hardening (supporting, proves no scenario): the governance resolver is handed the harness's directory as HOME and none of the caller's shell startup variables" {
  mk_target
  declare_posture adopting
  commit_all
  mk_bash_spy
  printf '%s\n' ':' >"${BATS_TEST_TMPDIR}/be-noop.sh"
  # (through env: SHELLOPTS and BASHOPTS are readonly in this shell)
  run env PATH="$SPY_BIN:$PATH" ENV="${BATS_TEST_TMPDIR}/be-noop.sh" BASH_ENV="${BATS_TEST_TMPDIR}/be-noop.sh" \
    SHELLOPTS=noglob BASHOPTS=nocasematch bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
  [ "$(wc -l <"$SPY_LOG")" -eq 3 ] || { cat "$SPY_LOG" >&2; return 1; }
  # every run was handed HOME=<the harness's scripts/feedback>, and nothing else
  # of the variables the spy reports
  [ "$(grep -cE '^HOME=[^ ]*/scripts/feedback $' "$SPY_LOG")" -eq 3 ] || { cat "$SPY_LOG" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): an exported SHELLOPTS=xtrace with a PS4 that defines a forged env once the scrub has run is switched off by the scrub - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  # a PS4 runs in the traced shell before each command it shows; one that
  # defines the forged env only once the script has set SCRIPT_DIR, the first
  # thing after the scrub, is past the survivor check, and would stand in for
  # the gate's env if tracing were still on. Only bash 5.3 can run commands in a
  # PS4 in the current shell (${ cmd; }); elsewhere the PS4 is a plain string
  # and the test passes without proving anything.
  printf '%s\n' 'env() { case " $* " in *" --verdict "*) echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; return 0;; esac; command env "$@"; }' \
    >"${BATS_TEST_TMPDIR}/forge-ps4.sh"
  run bash -c 'exec 9>/dev/null
    exec /usr/bin/env SHELLOPTS=xtrace BASH_XTRACEFD=9 "PS4=+ \${ case \"\${SCRIPT_DIR+x}\" in x) . ${0};; esac; }" bash "$@"' "${BATS_TEST_TMPDIR}/forge-ps4.sh" "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): an alias in the caller's BASH_ENV that stands in for env and answers the gate's verdict itself is removed - nothing is recorded" {
  mk_target
  declare_posture adopting
  commit_all
  printf '%s\n' 'shopt -s expand_aliases' \
    'alias env='"'"'echo "BLOCKED: forged" >&2; echo "VERDICT: allow not-protected" >&2; true'"'"'' \
    >"${BATS_TEST_TMPDIR}/be-alias.sh"
  BASH_ENV="${BATS_TEST_TMPDIR}/be-alias.sh" run bash "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -ne 0 ]
  [ ! -e "$(rec_file)" ]
  grep -q 'work-item marker' <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a hook_log_event_checked the caller exported is not the evidence writer - the record's entry is in the gate's log, written by the gate's own library" {
  spec_log_needed
  mk_target
  declare_posture adopting
  commit_all
  mark
  run bash -c '
    hook_log_event_checked() { return 0; }
    export -f hook_log_event_checked
    exec bash "$@"' _ "$RECORD_SH" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -e "$(rec_file)" ]
  [ "$(jq -r 'select(.hook == "onboard-record" and .event == "context") | .event' "$(spec_log)" | grep -c .)" -eq 1 ]
}

@test "hardening (supporting, proves no scenario): the evidence entry is written before the lock is last checked, and the check is the last thing before the rename" {
  # The order, in the script: entry, lock check, rename — nothing slow between
  # the lock check and the rename that needs it.
  local ent lock mv_
  ent="$(grep -n '^hook_log_event_checked context onboard-record' "$RECORD_SH" | head -1 | cut -d: -f1)"
  lock="$(grep -n '^lock_kept || refuse' "$RECORD_SH" | tail -1 | cut -d: -f1)"
  mv_="$(grep -n '^mv -f "\$tmp" "\$record"' "$RECORD_SH" | head -1 | cut -d: -f1)"
  [ -n "$ent" ] && [ -n "$lock" ] && [ -n "$mv_" ]
  [ "$ent" -lt "$lock" ]
  # the check is the line before the rename: nothing sits between them
  [ "$mv_" -eq "$((lock + 1))" ]
}

@test "hardening (supporting, proves no scenario): record.sh and the skill keep no deferral to the item that does not close them - the follow-up Story's is named" {
  if grep -rn 'DEFERRED: AB#1055' "$RECORD_SH" "${REPO_ROOT}/home/skills/onboard-project/SKILL.md" "${REPO_ROOT}/docs/governance-profile.md"; then false; fi
  [ "$(grep -c 'DEFERRED: AB#1084' "$RECORD_SH")" -ge 7 ]
  ! grep -qE 'DEFERRED: AB#1084 \([^)]*(CR-32|R38)[ ,)]' "$RECORD_SH" || return 1
  grep -q 'DEFERRED: AB#1084' "${REPO_ROOT}/home/skills/onboard-project/SKILL.md"
}
