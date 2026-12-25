#!/usr/bin/env bats
# @verifies REQ-512
#
# AB#594 — the drain's mandatory bar must be HOST-VALID: it selects
# `bats --jobs N` only when GNU `parallel` is present, and runs serially
# otherwise, so a host without `parallel` does not eject a good change as a
# false negative (bats-core fails closed under `--jobs` with no parallel).

setup() {
  REPO="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
  BAR="${REPO}/scripts/drain/verification-bar.sh"
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/verification-bar-bats.XXXXXX")"
  # The host-wide bar lock (AB#883) must never be the operator's real one:
  # every bar these tests start takes it HERE (the env -i runs below pass it
  # explicitly). An inherited VBAR_LOCK_HELD (this suite running inside a bar,
  # or a queue gate) would make the lock tests vacuous, so it is cleared.
  export VBAR_LOCK_FILE="$TMP/host-bar.lock"
  unset VBAR_LOCK_HELD VBAR_LOCK_MAX_POLLS
  # Per-file timing is opt-in (AB#793): a VBAR_TIMING inherited from an
  # operator's run-clean must not decide what a test's bar does.
  unset VBAR_TIMING
  # Process groups a test started in the background (_bg); teardown kills them
  # even when an assertion failed before the test's own kill/wait (AB#883).
  BG_PGIDS=()
}

teardown() {
  local p
  for p in ${BG_PGIDS[@]+"${BG_PGIDS[@]}"}; do
    kill -TERM -- "-$p" 2>/dev/null || kill -TERM "$p" 2>/dev/null || true
  done
  if [ -n "${TMP:-}" ]; then
    chmod -R u+w "$TMP" 2>/dev/null || true
    rm -rf "$TMP"
  fi
  true
}

# An ISOLATED bin holding only the externals the selector needs — bash (so
# `env PATH=… bash` resolves), getconf and sysctl for the core count — and
# NOTHING else. Whether `parallel` is "present" is then controlled purely by
# whether we drop a fake one in here, not by the host's real PATH: on Linux CI
# the real `parallel` lives in /usr/bin (apt), so a `/usr/bin:/bin` PATH would
# NOT exclude it — the bug this test exists to guard would go undetected.
_isolated_bin() {
  mkdir -p "$TMP/bin"
  local t p
  for t in bash getconf sysctl; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$TMP/bin/$t"
  done
  printf '%s' "$TMP/bin"
}

@test "AB#594: verification-bar runs serially when GNU parallel is absent" {
  bin="$(_isolated_bin)"   # no `parallel` in here
  run env -i PATH="$bin" bash "$BAR" bats-jobs-args
  echo "status=$status output=[$output]"
  [ "$status" -eq 0 ]
  # Nothing but whitespace: serial bats, no --jobs.
  [ -z "$(printf '%s' "$output" | tr -d '[:space:]')" ]
}

@test "AB#594: verification-bar uses --jobs only when GNU parallel is present" {
  bin="$(_isolated_bin)"
  printf '#!/bin/sh\nexit 0\n' >"$bin/parallel"   # a fake parallel makes the check succeed
  chmod +x "$bin/parallel"
  run env -i PATH="$bin" bash "$BAR" bats-jobs-args
  echo "status=$status output=[$output]"
  [ "$status" -eq 0 ]
  [[ "$output" == *"--jobs "* ]]
  # Within-file parallelism stays off — some suites are unsafe under it (CI parity).
  [[ "$output" == *"--no-parallelize-within-files"* ]]
}

@test "AB#594: an unknown subcommand fails closed with usage" {
  run bash "$BAR" frobnicate
  [ "$status" -eq 64 ]
  [[ "$output" == *"usage:"* ]]
}

# AB#661: still fails closed, now with 66 (EX_NOINPUT) -- 65 is reserved for the
# bats-version check, which run-clean performs first (hence the pinned stub).
@test "AB#594: run-clean fails closed on a path that is not a git worktree (exit 66)" {
  mkdir -p "$TMP/notrepo" "$TMP/pinbin"
  pin="$(sed -n 's/^BATS_PINNED="\(.*\)"/\1/p' "${REPO}/scripts/lint-shell.sh")"
  printf '#!/usr/bin/env bash\necho "Bats %s"\n' "$pin" >"$TMP/pinbin/bats"
  chmod +x "$TMP/pinbin/bats"
  run env PATH="$TMP/pinbin:$PATH" bash "$BAR" run-clean "$TMP/notrepo"
  echo "status=$status output=$output"
  [ "$status" -eq 66 ]
  [[ "$output" == *"is not a git worktree"* ]]
}

@test "AB#594: an unknown subcommand reports usage naming run-clean (exit 64)" {
  run bash "$BAR" bogus-subcommand
  echo "status=$status output=$output"
  [ "$status" -eq 64 ]
  [[ "$output" == *run-clean* ]]
}

@test "AB#601: run-clean's clone survives an ambient failing core.hooksPath (the AB#594 path)" {
  # A source repo to clone.
  src="$TMP/src"; mkdir -p "$src"
  git init -q "$src"
  git -C "$src" config user.email t@e.test
  git -C "$src" config user.name Tester
  git -C "$src" config commit.gpgsign false
  printf 'x\n' >"$src/f.txt"; git -C "$src" add -A; git -C "$src" commit -q -m init

  # An ambient (global) core.hooksPath whose post-checkout hook FAILS — this is
  # what fires during the clone's OWN checkout and produced the false negative.
  hooks="$TMP/hooks"; mkdir -p "$hooks"
  printf '#!/bin/sh\nexit 1\n' >"$hooks/post-checkout"; chmod +x "$hooks/post-checkout"
  gcfg="$TMP/gitconfig"; git config --file "$gcfg" core.hooksPath "$hooks"

  # Sanity: a PLAIN clone under this ambient config fails (reproduces the bug).
  run env GIT_CONFIG_GLOBAL="$gcfg" HOME="$TMP" git clone --quiet --local "$src" "$TMP/plain"
  [ "$status" -ne 0 ]

  # _vbar_clean_clone must SURVIVE it (dispatch is BASH_SOURCE-guarded, so
  # sourcing runs no bar). It must clone AND leave core.hooksPath neutralised.
  run env GIT_CONFIG_GLOBAL="$gcfg" HOME="$TMP" bash -c "source '$BAR'; _vbar_clean_clone '$src' '$TMP/clean'"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ -f "$TMP/clean/f.txt" ]
  [ "$(git -C "$TMP/clean" config core.hooksPath)" = "/dev/null" ]
}

# AB#962 — ONE serial list, and both sides run every .bats file exactly once.
# The serial-sensitive files (real-tree writers req-286/req-323, port-
# conformance's claim-race test; AB#616) are listed once, in the bar's
# _VBAR_SERIAL_FILES, and ci.yml reads them through scripts/ci/shard.sh, which
# reads `verification-bar.sh bats-serial-files`. The parity is checked by
# RUNNING each side, not by parsing its text: the bar end to end, and ci.yml's
# two bats steps once per shard of its `bats` matrix (AB#1097: SHARD_INDEX and
# SHARD_COUNT as Actions sets them), each against a mirror of this repo's
# tests/ tree with a bats stub that logs its arguments, and each side's runs
# compared to the full `find tests -name '*.bats'`. So a file dropped by any
# means (grep -v, a narrowed find root, a fixed or miscounted shard, a shortened
# serial step), or run in a pool AND the serial step, or in two shards, is red
# on the side that did it. Each side runs the serial list exactly once, alone
# and in order, and every pool run is pinned to its exact arguments (the pool
# flags, then only .bats paths); each CI step must fail when its bats does, so
# a CI step that runs fewer tests than its files, or ignores a bats failure, is
# red too (a shard with no file for a step may skip bats, and must exit 0). The
# CI steps run in the environment Actions gives them, and may read no variable
# but their own, so a step that branches on the CI environment is red as well.
# This replaces the AB#616/AB#793 text parsers. AB#881 still holds: the REQ-710
# timing file runs in a pool on both sides (its bounds are on CPU time, which
# pool load does not change).

# The two ci.yml steps that run the bats suites, by their exact names. A rename
# makes the extraction below fail loudly, never pass vacuously.
_CI_SERIAL_STEP='BATS serial-sensitive files (verification-bar.sh bats-serial-files)'
_CI_POOL_STEP='BATS requirements + harness minus the serial-sensitive files (single --jobs pool)'
_TIMING_FILE='tests/harness/gate-hooks-req-710-timing.bats'

# _all_bats — every .bats file under tests/ in THIS repo, sorted: what the two
# steps of each side must run between them, each exactly once.
_all_bats() { (cd "$REPO" && find tests -name '*.bats' | LC_ALL=C sort); }

# _mirror — $TMP/mirror: every path _all_bats prints (as an empty file),
# passing lint/validate stubs (lint-shell.sh also carries the pin, which the bar
# reads next to itself), this repo's bar at scripts/drain/, and its CI shard
# assigner and timing table; all of it in a git index, since the assigner's
# file set is `git ls-files` (as on CI's checkout). Echoes its path.
_mirror() {
  local m="$TMP/mirror" f
  rm -rf "$m"
  mkdir -p "$m/scripts/drain" "$m/scripts/ci"
  printf 'BATS_PINNED="%s"\nexit 0\n' "$(_pin)" >"$m/scripts/lint-shell.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$m/scripts/validate-config.sh"
  cp "$BAR" "$m/scripts/drain/verification-bar.sh"
  cp "${REPO}/scripts/ci/shard.sh" "$m/scripts/ci/shard.sh"
  while IFS= read -r f; do
    mkdir -p "$m/${f%/*}"
    : >"$m/$f"
  done < <(_all_bats)
  cp "${REPO}/tests/bar-timing.tsv" "$m/tests/bar-timing.tsv"
  git -C "$m" init -q
  git -C "$m" add -A
  printf '%s' "$m"
}

# _bar_runs <mirror> — run the mirror's bar end to end (`run`) with the stub
# bats; print each bats run's arguments, one run per line.
_bar_runs() {
  local m="$1" bin
  bin="$(_bar_bin)"
  _stub_bats "$(_pin)"
  rm -f "$TMP/bats-runs.log"
  env -i PATH="$bin" VBAR_LOCK_FILE="$VBAR_LOCK_FILE" \
    bash "$m/scripts/drain/verification-bar.sh" run "$m" >"$TMP/bar.out" 2>&1 \
    || { echo "FAIL: the bar exited non-zero:"; cat "$TMP/bar.out"; return 1; }
  cat "$TMP/bats-runs.log"
}

# _ci_step_run <ci.yml> <step name> — the `run:` script of the step named
# exactly <step name>, dedented (an inline `run: x` or a `run: |` block).
_ci_step_run() {
  awk -v want="$2" '
    function ind(s) { match(s, /^ */); return RLENGTH }
    !f && /^ *- name: / { n = $0; sub(/^ *- name: */, "", n)
                          if (n == want) { f = 1; si = ind($0) }
                          next }
    f == 1 && !/^ *$/ && ind($0) <= si { exit }
    f == 1 && /^ *run: *\| *$/ { f = 2; ri = ind($0); next }
    f == 1 && /^ *run: / { s = $0; sub(/^ *run: */, "", s); print s; exit }
    f == 2 && !/^ *$/ && ind($0) <= ri { exit }
    f == 2 { if (!bi && !/^ *$/) bi = ind($0); print substr($0, bi + 1) }' "$1"
}

# The environment Actions gives every step of ci.yml's bats job, whatever
# triggered it: CI and GITHUB_ACTIONS, and the hosted ubuntu-24.04 runner's
# RUNNER_OS, RUNNER_ARCH, RUNNER_ENVIRONMENT and ImageOS (_ci_runs adds the two
# per-run paths, GITHUB_WORKSPACE and RUNNER_TEMP, and the job's per-shard
# SHARD_INDEX and SHARD_COUNT). A step that branches on one
# of these is modelled on the branch CI takes. Variables whose value depends on
# the trigger (pull_request or a release's workflow_call: GITHUB_EVENT_NAME,
# GITHUB_REF, ...) are left out, since no one value models every run; _ci_vars
# makes a step that reads any of them red instead.
# LANG=C.UTF-8 is the hosted runner's locale (taken as given; nothing here
# checks it). It is also load-bearing on macOS: with no locale at all, Homebrew
# bash 5.3 was seen to die of SIGSEGV in about 1 in 12 runs of scripts/ci/shard.sh
# (AB#1097), which would read as a step failing before it ran bats.
_CI_ENV=(CI=true GITHUB_ACTIONS=true RUNNER_OS=Linux RUNNER_ARCH=X64 RUNNER_ENVIRONMENT=github-hosted ImageOS=ubuntu24 LANG=C.UTF-8)

# The shell variables ci.yml's two bats steps read, and the only ones they may.
_CI_STEP_VARS='files SHARD_COUNT SHARD_INDEX'

# _ci_shards <ci.yml> — how many runners the bats job's matrix starts: the
# length of its one `shard` list. Actions numbers them itself (strategy.job-index
# 0 .. job-total - 1), and ci-shard.bats pins the job's SHARD_INDEX and
# SHARD_COUNT to exactly those.
_ci_shards() {
  ruby -ryaml -e '
    m = YAML.safe_load(File.read(ARGV[0]), aliases: true).dig("jobs", "bats", "strategy", "matrix")
    abort("jobs.bats.strategy.matrix is not one `shard` list: #{m.inspect}") unless m.is_a?(Hash) && m.keys == ["shard"] && m["shard"].is_a?(Array) && !m["shard"].empty?
    print m["shard"].size' "$1"
}

# _ci_runs <ci.yml> <mirror> — run ci.yml's two bats steps, in order, once per
# shard of the bats matrix (_ci_shards), from the mirror's root as Actions does
# (`bash -e <script>`: ci.yml sets no `shell:`), with a stub bats (and a stub
# nproc, which macOS lacks) in an environment of only PATH, HOME, _CI_ENV and
# the shard's SHARD_INDEX and SHARD_COUNT, whatever this test itself runs under;
# print each bats run as `serial <args>` or `pool <args>` by the step that ran
# it, one run per line (each argument `%q`-quoted, so one argument holding a
# space is not two paths).
# Each step runs twice. First its bats FAILS once (exit 3, then it would pass):
# the step must fail, so `|| true`, `|| <retry>`, `| tee`, `set +e`, `!`, a
# background `&` and the like are red. A step that never ran bats (its shard
# holds no file for it) must exit 0 and is logged as running nothing; one that
# failed before it ran bats is red. Then bats passes, and the step's runs are
# logged. Any BATS_* variable bats sees is red too (an env-prefixed bats, e.g.
# BATS_NO_FAIL_FOCUS_RUN=1, is a command-line change the arguments do not show).
# DEFERRED: AB#1100 (R2 R3 R4 R5 R6)
_ci_runs() {
  local ci="$1" m="$2" name script kind n i rc
  local -a ce=(PATH="$TMP/cibin:$PATH" HOME="$HOME" "${_CI_ENV[@]}" GITHUB_WORKSPACE="$m" RUNNER_TEMP="$TMP/runner-temp")
  n="$(_ci_shards "$ci" 2>&1)" || { echo "FAIL: ci.yml: $n"; return 1; }
  mkdir -p "$TMP/cibin" "$TMP/runner-temp"
  cat >"$TMP/cibin/bats" <<EOF
#!/usr/bin/env bash
env | grep '^BATS_' >>"$TMP/ci-env.log"
printf -v a '%q ' "\$@"
printf '%s\n' "\${a% }" >>"$TMP/ci-step-runs.log"
if [ -e "$TMP/ci-fail-once" ]; then rm -f "$TMP/ci-fail-once"; exit 3; fi
exit 0
EOF
  printf '#!/bin/sh\necho 4\n' >"$TMP/cibin/nproc"
  chmod +x "$TMP/cibin/bats" "$TMP/cibin/nproc"
  : >"$TMP/ci-runs.log"
  rm -f "$TMP/ci-env.log"
  i=0
  while [ "$i" -lt "$n" ]; do
    for name in "$_CI_SERIAL_STEP" "$_CI_POOL_STEP"; do
      kind=pool
      [ "$name" != "$_CI_SERIAL_STEP" ] || kind=serial
      script="$(_ci_step_run "$ci" "$name")"
      [ -n "$script" ] || { echo "FAIL: ci.yml has no step named '$name' with a run: script"; return 1; }
      printf '%s\n' "$script" >"$TMP/ci-step.sh"
      # bats fails once: the step must fail (its runs are not kept), unless it
      # never ran bats, when it must pass
      : >"$TMP/ci-step-runs.log"
      : >"$TMP/ci-fail-once"
      rc=0
      (cd "$m" && env -i "${ce[@]}" SHARD_INDEX="$i" SHARD_COUNT="$n" bash -e "$TMP/ci-step.sh") >"$TMP/ci-step.out" 2>&1 || rc=$?
      if [ -e "$TMP/ci-fail-once" ]; then
        rm -f "$TMP/ci-fail-once"
        [ "$rc" -eq 0 ] \
          || { echo "FAIL: ci.yml step '$name' failed before it ran bats (shard $i of $n, exit $rc):"; cat "$TMP/ci-step.out"; return 1; }
      elif [ "$rc" -eq 0 ]; then
        echo "FAIL: ci.yml step '$name' exits 0 when bats fails (shard $i of $n)"
        return 1
      fi
      # bats passes: the step must pass, and its runs are logged
      : >"$TMP/ci-step-runs.log"
      (cd "$m" && env -i "${ce[@]}" SHARD_INDEX="$i" SHARD_COUNT="$n" bash -e "$TMP/ci-step.sh") >"$TMP/ci-step.out" 2>&1 \
        || { echo "FAIL: ci.yml step '$name' failed (shard $i of $n, exit $?):"; cat "$TMP/ci-step.out"; return 1; }
      sed "s/^/$kind /" "$TMP/ci-step-runs.log" >>"$TMP/ci-runs.log"
    done
    i=$((i + 1))
  done
  [ ! -s "$TMP/ci-env.log" ] || { echo "FAIL: ci.yml runs bats with BATS_* set:"; cat "$TMP/ci-env.log"; return 1; }
  cat "$TMP/ci-runs.log"
}

# _ci_reads <script> — what a step's `run:` script reads from its environment,
# one per line, sorted: each variable it names as $NAME, ${NAME…}, ${#NAME},
# ${!NAME…} or in a `-v NAME` test; `env` or `printenv` where either is run as a
# command; and `((arithmetic))` for any (( or let, which read variables by bare
# name. Read from the text, so a read in a comment or a quoted string counts.
_ci_reads() {
  {
    grep -oE '\$[{]?[#!]?[A-Za-z_][A-Za-z0-9_]*' <<<"$1" | sed -E 's/^\$[{]?[#!]?//' || true
    grep -oE '(\[\[?|test)[[:space:]]+-v[[:space:]]+[A-Za-z_][A-Za-z0-9_]*' <<<"$1" | sed -E 's/.*-v[[:space:]]+//' || true
    grep -oE '(^|[;&|({[:space:]])(env|printenv)([;&|)[:space:]]|$)' <<<"$1" | grep -oE 'env|printenv' || true
    grep -qE '[(][(]|(^|[;&|({[:space:]])let[[:space:]]' <<<"$1" && echo '((arithmetic))' || true
  } | LC_ALL=C sort -u
}

# _ci_vars <ci.yml> — 0 iff each of ci.yml's two bats steps reads no variable
# but _CI_STEP_VARS (_ci_reads). A step that branches on a variable _CI_ENV does
# not set (or sets to one value of several) would be modelled by _ci_runs on a
# branch CI may not take; this makes any such read red, whichever it is.
_ci_vars() {
  local ci="$1" name script v bad
  for name in "$_CI_SERIAL_STEP" "$_CI_POOL_STEP"; do
    script="$(_ci_step_run "$ci" "$name")"
    [ -n "$script" ] || { echo "FAIL: ci.yml has no step named '$name' with a run: script"; return 1; }
    bad=""
    while IFS= read -r v; do
      [ -n "$v" ] || continue
      case " $_CI_STEP_VARS " in *" $v "*) ;; *) bad="$bad $v" ;; esac
    done < <(_ci_reads "$script")
    [ -z "$bad" ] \
      || { echo "FAIL: ci.yml step '$name' reads more than ${_CI_STEP_VARS// /, }:$bad"; return 1; }
  done
}

# _bats_files <line> — the .bats arguments of one logged bats run, sorted.
_bats_files() { tr ' ' '\n' <<<"$1" | grep '\.bats$' | LC_ALL=C sort || true; }

# _pool_flags <side> <mirror> — the exact flags <side>'s pool run must start
# with: on ci.yml a --jobs pool (stub nproc: 4) that keeps each file's tests in
# order (AB#540); on the bar, what the mirror's bar prints for its own PATH
# (_bar_bin has no GNU parallel, so nothing).
_pool_flags() {
  case "$1" in
    ci.yml) printf '%s' '--jobs 4 --no-parallelize-within-files' ;;
    bar) env -i PATH="$(_bar_bin)" bash "$2/scripts/drain/verification-bar.sh" bats-jobs-args | tr -d '\n' ;;
  esac
}

# _check_runs <side> <mirror> <runs> — 0 iff <runs> (one bats run per line) has
# exactly one serial-step run, whose arguments are exactly the mirror bar's
# `bats-serial-files` in order and nothing else; at least one pool run, each
# with exactly <side>'s pool flags followed only by tests/ .bats paths, one of
# them holding the REQ-710 timing file; and together they run every .bats file
# under tests/ exactly once. The bar's <runs> are its two bats runs, the serial
# step then its one pool; ci.yml's are _ci_runs' `serial <args>` / `pool <args>`
# lines over every shard. Prints what is wrong on failure.
_check_runs() {
  local side="$1" m="$2" runs="$3" serial n l kind args flags rest t ns=0 np=0 sargs="" pfiles="" all want
  local -a toks=()
  serial="$(bash "$m/scripts/drain/verification-bar.sh" bats-serial-files)"
  want="$(_all_bats)"
  [ -n "$serial" ] || { echo "FAIL: bats-serial-files printed nothing"; return 1; }
  if [ "$side" = bar ]; then
    n="$(awk 'END { print NR }' <<<"$runs")"
    [ "$n" -eq 2 ] \
      || { printf 'FAIL: %s: %s bats runs, want 2 (the serial step, then one pool):\n%s\n' "$side" "$n" "$runs"; return 1; }
    runs="serial $(sed -n 1p <<<"$runs")"$'\n'"pool $(sed -n 2p <<<"$runs")"
  fi
  flags="$(_pool_flags "$side" "$m")"
  while IFS= read -r l; do
    [ -n "$l" ] || continue
    kind="${l%% *}"
    args=""
    [ "$kind" = "$l" ] || args="${l#* }"
    case "$kind" in
      serial)
        ns=$((ns + 1))
        sargs="$args"
        ;;
      pool)
        np=$((np + 1))
        rest="$args"
        if [ -n "$flags" ]; then
          [[ "$args" == "$flags "* ]] \
            || { printf 'FAIL: %s: the pool does not run with exactly "%s" before its files:\n%s\n' "$side" "$flags" "$args"; return 1; }
          rest="${args#"$flags "}"
        fi
        toks=()
        read -r -a toks <<<"$rest" || true
        for t in ${toks[@]+"${toks[@]}"}; do
          [[ "$t" == tests/*.bats ]] \
            || { printf 'FAIL: %s: the pool runs "%s" after its flags, which is not a tests/ .bats path:\n%s\n' "$side" "$t" "$args"; return 1; }
        done
        pfiles="${pfiles}$(_bats_files "$rest")"$'\n'
        ;;
      *) printf 'FAIL: %s: a bats run from no known step: %s\n' "$side" "$l"; return 1 ;;
    esac
  done <<<"$runs"
  [ "$ns" -eq 1 ] \
    || { printf 'FAIL: %s: %s serial-step runs, want exactly 1 (every serial-sensitive file in one shard, run once):\n%s\n' "$side" "$ns" "$runs"; return 1; }
  [ "$np" -ge 1 ] || { printf 'FAIL: %s: no pool run:\n%s\n' "$side" "$runs"; return 1; }
  [ "$sargs" = "${serial//$'\n'/ }" ] \
    || { printf 'FAIL: %s: the serial step ran:\n%s\nbut bats-serial-files is:\n%s\n' "$side" "$sargs" "${serial//$'\n'/ }"; return 1; }
  pfiles="$(grep -v '^$' <<<"$pfiles" || true)"
  all="$(printf '%s\n%s\n' "$(_bats_files "$sargs")" "$pfiles" | grep -v '^$' | LC_ALL=C sort)"
  if [ "$all" != "$want" ]; then
    echo "FAIL: $side: the serial step + the pool do not run every .bats file under tests/ exactly once"
    echo "never run:"
    comm -23 <(printf '%s\n' "$want") <(printf '%s\n' "$all" | uniq)
    echo "run twice:"
    uniq -d <<<"$all"
    echo "not a .bats file under tests/:"
    comm -13 <(printf '%s\n' "$want") <(printf '%s\n' "$all" | uniq)
    return 1
  fi
  grep -qxF "$_TIMING_FILE" <<<"$pfiles" \
    || { echo "FAIL: $side: the REQ-710 timing file is not in the pool; its bounds are on CPU time, so it runs there (AB#881)"; return 1; }
}

@test "AB#962: bats-serial-files prints the one serial list -- existing files, no gate-hooks file -- and neither ci.yml, its shard assigner nor the bar names it anywhere else" {
  local ci="${REPO}/.github/workflows/ci.yml" shard="${REPO}/scripts/ci/shard.sh" f n=0 hits
  # the greps below swallow a missing file (`|| true`), so it must exist
  [ -f "$ci" ] || { echo "no $ci"; return 1; }
  [ -f "$shard" ] || { echo "no $shard"; return 1; }
  run bash "$BAR" bats-serial-files
  echo "$output"
  [ "$status" -eq 0 ]
  while IFS= read -r f; do
    n=$((n + 1))
    [ -f "${REPO}/$f" ] || { echo "not a file: $f"; return 1; }
    [[ "$f" == tests/requirements/*.bats || "$f" == tests/harness/*.bats ]] || { echo "outside the two suites: $f"; return 1; }
    # AB#881: every gate-hooks file runs in the pool (CPU-time bounds)
    [[ "${f##*/}" != gate-hooks* ]] || { echo "a gate-hooks file is serial: $f"; return 1; }
    # one copy: ci.yml names no serial file outside its comments, and the bar
    # names each exactly once outside its comments (in the list itself)
    hits="$(grep -v '^[[:space:]]*#' "$ci" | grep -F "${f##*/}" || true)"
    [ -z "$hits" ] || { echo "ci.yml names $f itself: $hits"; return 1; }
    # AB#1097: nor does scripts/ci/shard.sh, which reads the list from the bar
    hits="$(grep -v '^[[:space:]]*#' "$shard" | grep -F "${f##*/}" || true)"
    [ -z "$hits" ] || { echo "scripts/ci/shard.sh names $f itself: $hits"; return 1; }
    [ "$(grep -v '^[[:space:]]*#' "$BAR" | grep -cF "${f##*/}")" -eq 1 ] \
      || { echo "the bar names $f more than once outside comments"; return 1; }
  done <<<"$output"
  [ "$n" -eq 3 ]
}

@test "AB#962: the bar and ci.yml each run every .bats file under tests/ exactly once -- the serial list once, alone and first, then ONE pool on the bar (AB#616) and one pool per CI shard (AB#1097), holding the REQ-710 timing file (AB#881); ci.yml's steps read no variable but their own" {
  local ci="${REPO}/.github/workflows/ci.yml" m runs
  [ "$(grep -c '^@test ' "${REPO}/${_TIMING_FILE}")" -ge 1 ]
  m="$(_mirror)"
  runs="$(_bar_runs "$m")" || { echo "$runs"; return 1; }
  run _check_runs bar "$m" "$runs"
  echo "$output"
  [ "$status" -eq 0 ]
  run _ci_vars "$ci"
  echo "$output"
  [ "$status" -eq 0 ]
  runs="$(_ci_runs "$ci" "$m")" || { echo "$runs"; return 1; }
  run _check_runs ci.yml "$m" "$runs"
  echo "$output"
  [ "$status" -eq 0 ]
}

# _mutate <src> <dst> <sed-expr> — <dst> is <src> with exactly ONE line changed
# by <sed-expr> (else the red that follows would be vacuous, or red for another
# reason); `run` + status, because a bare `! cmd` never fails a bats test.
_mutate() {
  sed "$3" "$1" >"$2"
  run diff "$1" "$2"
  [ "$status" -eq 1 ] || { echo "mutation did not apply: $3"; return 1; }
  [ "$(grep -c '^[<>]' <<<"$output")" -eq 2 ] || { echo "mutation changed other than one line: $3"; return 1; }
}

# _red <side> <mirror> <runs> <want-substring> — _check_runs is red on <runs>,
# and says <want-substring>.
_red() {
  run _check_runs "$1" "$2" "$3"
  echo "$output"
  [ "$status" -ne 0 ] || { echo "NOT RED: $4"; return 1; }
  [[ "$output" == *"$4"* ]] || { echo "red, but not for: $4"; return 1; }
}

# _ci_red <ci.yml> <mirror> <want-substring> — _ci_runs itself is red on
# <ci.yml>, and says <want-substring>.
_ci_red() {
  run _ci_runs "$1" "$2"
  echo "$output"
  [ "$status" -ne 0 ] || { echo "NOT RED: $3"; return 1; }
  [[ "$output" == *"$3"* ]] || { echo "red, but not for: $3"; return 1; }
}

# _vars_red <ci.yml> <want-substring> — _ci_vars is red on <ci.yml>, and says
# <want-substring>.
_vars_red() {
  run _ci_vars "$1"
  echo "$output"
  [ "$status" -ne 0 ] || { echo "NOT RED: $2"; return 1; }
  [[ "$output" == *"$2"* ]] || { echo "red, but not for: $2"; return 1; }
}

@test "AB#962: the run-based parity has teeth -- a file dropped by either side (a narrowed find root, -path, grep -v, a fixed or miscounted shard, a short serial step), a file run twice, the serial list run in every shard, the REQ-710 file made serial, a CI step that runs fewer tests (filter, count, env), ignores a bats failure or branches on the CI environment is red" {
  local ci="${REPO}/.github/workflows/ci.yml" m runs d='tests/harness/install.bats'
  local nl=$'\n'
  [ -f "${REPO}/${d}" ]
  m="$(_mirror)"

  # --- the bar: scratch copies, run from the mirror ---
  # a narrowed find root: the harness suite is never run
  _mutate "$BAR" "$TMP/bar.sh" "s#(find tests/requirements tests/harness -name '\*\.bats' -print0)#(find tests/requirements -name '*.bats' -print0)#"
  cp "$TMP/bar.sh" "$m/scripts/drain/verification-bar.sh"
  runs="$(_bar_runs "$m")" || { echo "$runs"; return 1; }
  _red bar "$m" "$runs" "never run:${nl}tests/harness/"
  _red bar "$m" "$runs" "${nl}${d}${nl}"
  # a -path exclusion drops one file
  _mutate "$BAR" "$TMP/bar.sh" "s#-name '\*\.bats' -print0)#-name '*.bats' ! -path '*/install.bats' -print0)#"
  cp "$TMP/bar.sh" "$m/scripts/drain/verification-bar.sh"
  runs="$(_bar_runs "$m")" || { echo "$runs"; return 1; }
  _red bar "$m" "$runs" "never run:${nl}${d}${nl}run twice:${nl}not a"
  # the pool no longer leaves the serial files out: they run twice
  _mutate "$BAR" "$TMP/bar.sh" 's#_vbar_is_serial "\$f" || suite+=#suite+=#'
  cp "$TMP/bar.sh" "$m/scripts/drain/verification-bar.sh"
  runs="$(_bar_runs "$m")" || { echo "$runs"; return 1; }
  _red bar "$m" "$runs" "never run:${nl}run twice:${nl}tests/harness/port-conformance.bats${nl}"
  # the serial step drops the list's first file
  _mutate "$BAR" "$TMP/bar.sh" 's#_vbar_step_bats "\${_VBAR_SERIAL_FILES\[@\]}"#_vbar_step_bats "${_VBAR_SERIAL_FILES[@]:1}"#'
  cp "$TMP/bar.sh" "$m/scripts/drain/verification-bar.sh"
  runs="$(_bar_runs "$m")" || { echo "$runs"; return 1; }
  _red bar "$m" "$runs" "FAIL: bar: the serial step ran:"
  # the REQ-710 timing file added to the one list: both sides agree, still red
  _mutate "$BAR" "$TMP/bar.sh" "s#^  tests/harness/port-conformance\.bats\$#  tests/harness/port-conformance.bats ${_TIMING_FILE}#"
  cp "$TMP/bar.sh" "$m/scripts/drain/verification-bar.sh"
  runs="$(_bar_runs "$m")" || { echo "$runs"; return 1; }
  _red bar "$m" "$runs" "FAIL: bar: the REQ-710 timing file is not in the pool"
  runs="$(_ci_runs "$ci" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "FAIL: ci.yml: the REQ-710 timing file is not in the pool"

  # --- ci.yml: scratch copies, run with the mirror's (real) bar ---
  cp "$BAR" "$m/scripts/drain/verification-bar.sh"
  local pool_line='files="$(bash scripts/ci/shard.sh --index "$SHARD_INDEX" --of "$SHARD_COUNT" --part pool)"'
  local serial_line='files="$(bash scripts/ci/shard.sh --index "$SHARD_INDEX" --of "$SHARD_COUNT" --part serial)"'
  grep -qF "$pool_line" "$ci"
  grep -qF "$serial_line" "$ci"
  # grep -v drops one file from a pool
  _mutate "$ci" "$TMP/ci.yml" 's#--part pool)"$#--part pool | grep -v install.bats)"#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "never run:${nl}${d}${nl}run twice:${nl}not a"
  # a fixed index: every runner runs shard 0's pool, the other pools never run
  _mutate "$ci" "$TMP/ci.yml" 's#--index "\$SHARD_INDEX" --of "\$SHARD_COUNT" --part pool#--index 0 --of "$SHARD_COUNT" --part pool#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "never run:${nl}tests/"
  _red ci.yml "$m" "$runs" "run twice:${nl}tests/"
  # a miscounted split: the pools of shards 4..7 of 8 never run
  _mutate "$ci" "$TMP/ci.yml" 's#--of "\$SHARD_COUNT" --part pool#--of 8 --part pool#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "never run:${nl}tests/"
  # the serial step drops the list's last file
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats \$files$#\1bats $(head -n 2 <<<"$files")#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "FAIL: ci.yml: the serial step ran:"
  # the pool no longer leaves the serial files out: they run twice
  _mutate "$ci" "$TMP/ci.yml" 's#--part pool)"$#--part all)"#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "never run:${nl}run twice:${nl}tests/harness/port-conformance.bats${nl}"
  # the serial step reads the list itself: every shard runs it
  _mutate "$ci" "$TMP/ci.yml" 's#--part serial)"$#--part serial)"; files="$(bash scripts/drain/verification-bar.sh bats-serial-files)"#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "FAIL: ci.yml: 4 serial-step runs, want exactly 1"
  # a renamed step is not found: red, never a vacuous pass
  _mutate "$ci" "$TMP/ci.yml" "s#- name: ${_CI_POOL_STEP}\$#- name: BATS pool#"
  _ci_red "$TMP/ci.yml" "$m" "FAIL: ci.yml has no step named '${_CI_POOL_STEP}'"
  # a matrix that is not one shard list is not modelled: red
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)shard: \[0, 1, 2, 3\]$#\1shard: 4#'
  _ci_red "$TMP/ci.yml" "$m" "FAIL: ci.yml: jobs.bats.strategy.matrix is not one \`shard\` list"

  # --- ci.yml: a step that runs fewer tests than its files (S1) ---
  # the serial step filters its tests: its arguments are exactly the list
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats \$files$#\1bats --filter x $files#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "FAIL: ci.yml: the serial step ran:"
  # the pool filters by tag: real bats runs `1..0` and exits 0
  _mutate "$ci" "$TMP/ci.yml" 's#--no-parallelize-within-files \$files$#--no-parallelize-within-files --filter-tags nope $files#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "FAIL: ci.yml: the pool runs \"--filter-tags\" after its flags"
  # the pool counts its tests instead of running them, ahead of the flags
  _mutate "$ci" "$TMP/ci.yml" 's#bats --jobs "\$(nproc)"#bats --count --jobs "$(nproc)"#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "FAIL: ci.yml: the pool does not run with exactly"
  # the pool loses --no-parallelize-within-files (AB#540)
  _mutate "$ci" "$TMP/ci.yml" 's#--no-parallelize-within-files \$files$#$files#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "FAIL: ci.yml: the pool does not run with exactly"
  # an env-prefixed bats: a focus-tagged file would then narrow the pool and pass
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats --jobs#\1BATS_NO_FAIL_FOCUS_RUN=1 bats --jobs#'
  _ci_red "$TMP/ci.yml" "$m" "FAIL: ci.yml runs bats with BATS_* set:${nl}BATS_NO_FAIL_FOCUS_RUN=1"

  # --- ci.yml: a step that ignores a bats failure (S1) ---
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats \$files$#\1bats $files || true#'
  _ci_red "$TMP/ci.yml" "$m" "FAIL: ci.yml step '${_CI_SERIAL_STEP}' exits 0 when bats fails"
  # a retry hides a failure as well as `|| true` does
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats \$files$#\1bats $files || bats $files#'
  _ci_red "$TMP/ci.yml" "$m" "FAIL: ci.yml step '${_CI_SERIAL_STEP}' exits 0 when bats fails"
  _mutate "$ci" "$TMP/ci.yml" 's#--no-parallelize-within-files \$files$#--no-parallelize-within-files $files || true#'
  _ci_red "$TMP/ci.yml" "$m" "FAIL: ci.yml step '${_CI_POOL_STEP}' exits 0 when bats fails"
  # a pipe without pipefail: the step's status is the last command's
  _mutate "$ci" "$TMP/ci.yml" 's#--no-parallelize-within-files \$files$#--no-parallelize-within-files $files | cat#'
  _ci_red "$TMP/ci.yml" "$m" "FAIL: ci.yml step '${_CI_POOL_STEP}' exits 0 when bats fails"
  # a shard with no file for a step skips bats; one that fails instead is red
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)echo "shard \$SHARD_INDEX of \$SHARD_COUNT holds no serial-sensitive file"$#\1false#'
  _ci_red "$TMP/ci.yml" "$m" "FAIL: ci.yml step '${_CI_SERIAL_STEP}' failed before it ran bats"

  # --- ci.yml: a step that branches on the CI environment (S2) ---
  local vs="FAIL: ci.yml step '${_CI_SERIAL_STEP}' reads more than files, SHARD_COUNT, SHARD_INDEX:"
  local vp="FAIL: ci.yml step '${_CI_POOL_STEP}' reads more than files, SHARD_COUNT, SHARD_INDEX:"
  # the serial step skips its tests on CI: _ci_runs takes CI's branch (CI=true),
  # so the serial list never runs
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats \$files$#\1[ -z "${CI:-}" ] || exit 0; bats $files#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "FAIL: ci.yml: 0 serial-step runs, want exactly 1"
  _vars_red "$TMP/ci.yml" "$vs CI"
  # the pool filters its tests only on Actions: _ci_runs sees the filter
  _mutate "$ci" "$TMP/ci.yml" "s#--no-parallelize-within-files \\\$files\$#--no-parallelize-within-files \${GITHUB_ACTIONS:+--filter-tags '!slow'} \$files#"
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  _red ci.yml "$m" "$runs" "FAIL: ci.yml: the pool runs \"--filter-tags\" after its flags"
  _vars_red "$TMP/ci.yml" "$vp GITHUB_ACTIONS"
  # a branch on a variable whose value depends on the trigger, which _CI_ENV
  # leaves out: the model runs it green, so only _ci_vars can see it
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats \$files$#\1[ "${GITHUB_EVENT_NAME:-}" != pull_request ] || exit 0; bats $files#'
  runs="$(_ci_runs "$TMP/ci.yml" "$m")" || { echo "$runs"; return 1; }
  run _check_runs ci.yml "$m" "$runs"
  echo "$output"
  [ "$status" -eq 0 ]
  _vars_red "$TMP/ci.yml" "$vs GITHUB_EVENT_NAME"
  # reads that name no $variable: a -v test, printenv, arithmetic
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats \$files$#\1[[ -v RUNNER_DEBUG ]] \&\& exit 0; bats $files#'
  _vars_red "$TMP/ci.yml" "$vs RUNNER_DEBUG"
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats \$files$#\1printenv RUNNER_DEBUG >/dev/null \&\& exit 0; bats $files#'
  _vars_red "$TMP/ci.yml" "$vs printenv"
  _mutate "$ci" "$TMP/ci.yml" 's#^\( *\)bats \$files$#\1(( RUNNER_DEBUG )) \&\& exit 0; bats $files#'
  _vars_red "$TMP/ci.yml" "$vs ((arithmetic))"
}

# ---------------------------------------------------------------------------
# AB#661 — version-hermetic bar: CI, the local bar and the queue gate run the
# pinned bats; anything else is a CONFIGURATION error (exit 65), never a failed
# change (exit 1), and nothing is run.
# ---------------------------------------------------------------------------

# The one sed expression CI and the bar both use to read the pin.
_PIN_SED='s/^BATS_PINNED="\(.*\)"/\1/p'

_pin() { sed -n "$_PIN_SED" "${REPO}/scripts/lint-shell.sh"; }

# An isolated bin with only what the bar needs, and NO real bats: whether bats
# exists, and which version it claims, is then decided by _stub_bats alone.
_bar_bin() {
  mkdir -p "$TMP/bin"
  local t p
  for t in bash sed head find getconf sysctl; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$TMP/bin/$t"
  done
  printf '%s' "$TMP/bin"
}

# _stub_bats <version> — a fake bats that reports <version>, and LOGS every other
# invocation (a suite run) to $TMP/bats-runs.log, then passes.
_stub_bats() {
  cat >"$TMP/bin/bats" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then echo "Bats $1"; exit 0; fi
echo "\$*" >>"$TMP/bats-runs.log"
exit 0
EOF
  chmod +x "$TMP/bin/bats"
}

# A throwaway repo whose lint/config steps pass (or exit <validate-rc>), with one
# .bats file in each suite directory, so `run` can go end to end on stubs.
_fake_repo() {
  local vrc="${1:-0}" r="$TMP/repo"
  mkdir -p "$r/scripts" "$r/tests/requirements" "$r/tests/harness"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$r/scripts/lint-shell.sh"
  printf '#!/usr/bin/env bash\nexit %s\n' "$vrc" >"$r/scripts/validate-config.sh"
  : >"$r/tests/requirements/req-1.bats"
  : >"$r/tests/harness/h.bats"
  printf '%s' "$r"
}

@test "AB#661: a wrong-version bats is refused with a configuration error and no suite runs" {
  bin="$(_bar_bin)"
  _stub_bats "0.0.1-wrong"
  repo="$(_fake_repo)"
  run env -i PATH="$bin" VBAR_LOCK_FILE="$VBAR_LOCK_FILE" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"CONFIGURATION ERROR"* ]]
  # Names BOTH versions, and says how to fix it.
  [[ "$output" == *"Bats 0.0.1-wrong"* ]]
  [[ "$output" == *"Bats $(_pin)"* ]]
  [[ "$output" == *"--branch v$(_pin)"* ]]
  # Fail-closed BEFORE anything ran: no lint, no bats suite.
  [[ "$output" != *"### shellcheck ###"* ]]
  [ ! -s "$TMP/bats-runs.log" ]
}

@test "AB#661: a missing bats is refused with a configuration error" {
  bin="$(_bar_bin)"   # no bats in here at all
  repo="$(_fake_repo)"
  run env -i PATH="$bin" VBAR_LOCK_FILE="$VBAR_LOCK_FILE" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"CONFIGURATION ERROR"* ]]
  [[ "$output" == *"not installed"* ]]
  [[ "$output" != *"### shellcheck ###"* ]]
}

@test "AB#661: bats-version-check refuses a wrong version with exit 65" {
  bin="$(_bar_bin)"
  _stub_bats "1.11.0"
  run env -i PATH="$bin" bash "$BAR" bats-version-check
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"Bats 1.11.0"* ]]
}

@test "AB#661: the pinned bats version passes the check and the bar proceeds to the suites" {
  bin="$(_bar_bin)"
  _stub_bats "$(_pin)"
  run env -i PATH="$bin" bash "$BAR" bats-version-check
  echo "check: status=$status output=$output"
  [ "$status" -eq 0 ]

  repo="$(_fake_repo)"
  run env -i PATH="$bin" VBAR_LOCK_FILE="$VBAR_LOCK_FILE" bash "$BAR" run "$repo"
  echo "run: status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  # Both bats steps ran (serial-sensitive + the pool).
  [ "$(awk 'END {print NR}' "$TMP/bats-runs.log")" -eq 2 ]
}

@test "AB#661: a bar step exiting 65 is a failed change (exit 1), not a configuration error" {
  # The steps run the TREE's own scripts; a tree must not be able to claim the
  # queue's "left queued, nothing ejected" path by exiting 65 itself.
  bin="$(_bar_bin)"
  _stub_bats "$(_pin)"
  repo="$(_fake_repo 65)"
  run env -i PATH="$bin" VBAR_LOCK_FILE="$VBAR_LOCK_FILE" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"step failed (exit 65)"* ]]
}

@test "AB#661: CI and the bar resolve the identical bats pin from lint-shell.sh" {
  local ci="${REPO}/.github/workflows/ci.yml" rel="${REPO}/.github/workflows/release.yml" wf
  pin="$(_pin)"
  [ -n "$pin" ]
  # The SAME sed expression appears verbatim in both workflows and in the bar…
  for wf in "$ci" "$rel"; do
    grep -qF "sed -n '${_PIN_SED}' scripts/lint-shell.sh" "$wf"
    # …each clones the tag built from it, never a second literal, and verifies
    # the clone against the SHA read from the same file.
    grep -qF -- '--branch "v${batsv}"' "$wf"
    # (a bare `! grep` mid-test is not an assertion in bats -- test emptiness)
    [ -z "$(grep -E -- '--branch v[0-9]' "$wf" || true)" ]
    grep -qF "sed -n 's/^BATS_PINNED_SHA=\"\\(.*\\)\"/\\1/p' scripts/lint-shell.sh" "$wf"
    # no hard-coded bats commit id left in the workflow (actions may pin SHAs)
    [ -z "$(grep -E '[0-9a-f]{40}' "$wf" | grep -i 'bats' || true)" ]
  done
  grep -qF "sed -n '${_PIN_SED}'" "$BAR"
  # …and the bar resolves exactly that value (its own resolver, sourced).
  [ "$(bash -c "source '$BAR'; _vbar_pinned_bats")" = "$pin" ]
}

@test "AB#661: a lint-shell step exiting 65 is a failed change (exit 1)" {
  bin="$(_bar_bin)"
  _stub_bats "$(_pin)"
  repo="$(_fake_repo)"
  printf '#!/usr/bin/env bash\nexit 65\n' >"$repo/scripts/lint-shell.sh"
  run env -i PATH="$bin" VBAR_LOCK_FILE="$VBAR_LOCK_FILE" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"step failed (exit 65)"* ]]
}

@test "AB#661: a bats suite step exiting 65 is a failed change (exit 1)" {
  bin="$(_bar_bin)"
  cat >"$bin/bats" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then echo "Bats $(_pin)"; exit 0; fi
exit 65
EOF
  chmod +x "$bin/bats"
  repo="$(_fake_repo)"
  run env -i PATH="$bin" VBAR_LOCK_FILE="$VBAR_LOCK_FILE" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"step failed (exit 65)"* ]]
}

@test "AB#661: a gated tree declaring a different pin cannot make a wrong bats acceptable" {
  bin="$(_bar_bin)"
  _stub_bats "0.0.1-wrong"
  repo="$(_fake_repo)"
  printf '#!/usr/bin/env bash\nBATS_PINNED="0.0.1-wrong"\nexit 0\n' >"$repo/scripts/lint-shell.sh"
  run env -i PATH="$bin" VBAR_LOCK_FILE="$VBAR_LOCK_FILE" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"Bats $(_pin)"* ]]
  [ ! -s "$TMP/bats-runs.log" ]
}

@test "AB#661: guard - a gated tree declaring a different pin does not reject the real pinned bats" {
  bin="$(_bar_bin)"
  _stub_bats "$(_pin)"
  repo="$(_fake_repo)"
  printf '#!/usr/bin/env bash\nBATS_PINNED="0.0.1-wrong"\nexit 0\n' >"$repo/scripts/lint-shell.sh"
  run env -i PATH="$bin" VBAR_LOCK_FILE="$VBAR_LOCK_FILE" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"### BAR GREEN ###"* ]]
}

# ---------------------------------------------------------------------------
# AB#661 review round: the workflows' "Install pinned bats" step, EXECUTED
# hermetically -- its run: block is extracted from the YAML and run against a
# stub `git` (whose clone drops a stub bats) in a throwaway RUNNER_TEMP, so the
# version and SHA checks are proven to fail the step, not just to be present.
# ---------------------------------------------------------------------------

# _install_step <workflow-file> <job> — print that job's "Install pinned bats" run block.
_install_step() {
  ruby -ryaml -e '
    wf = YAML.load_file(ARGV[0])
    s = wf["jobs"][ARGV[1]]["steps"].find { |x| x["name"] == "Install pinned bats" }
    abort("no Install pinned bats step in #{ARGV[0]}") unless s
    print s["run"]' "$1" "$2"
}

# _run_install_step <reported-version> <head-sha> — run ci.yml's install block in
# a fixture cwd holding the REAL scripts/lint-shell.sh, with a stub git whose
# clone produces a bats reporting <reported-version> at commit <head-sha>.
_run_install_step() {
  mkdir -p "$TMP/gitbin" "$TMP/wd/scripts" "$TMP/rt"
  cp "${REPO}/scripts/lint-shell.sh" "$TMP/wd/scripts/lint-shell.sh"
  : >"$TMP/ghpath"
  cat >"$TMP/gitbin/git" <<'EOF'
#!/usr/bin/env bash
echo "$*" >>"$STUB_GIT_LOG"
if [ "$1" = clone ]; then
  dest="${@: -1}"
  mkdir -p "$dest/bin"
  printf '#!/usr/bin/env bash\necho "Bats %s"\n' "$STUB_BATS_VERSION" >"$dest/bin/bats"
  chmod +x "$dest/bin/bats"
  exit 0
fi
if [ "$1" = -C ] && [ "$3" = rev-parse ] && [ "$4" = HEAD ]; then echo "$STUB_SHA"; exit 0; fi
echo "stub git: unexpected: $*" >&2
exit 1
EOF
  chmod +x "$TMP/gitbin/git"
  _install_step "${REPO}/.github/workflows/ci.yml" bats >"$TMP/step.sh"
  cd "$TMP/wd"
  # GitHub runs a bare `run:` block with `bash -e`.
  run env PATH="$TMP/gitbin:$PATH" RUNNER_TEMP="$TMP/rt" GITHUB_PATH="$TMP/ghpath" \
    STUB_GIT_LOG="$TMP/git.log" STUB_BATS_VERSION="$1" STUB_SHA="$2" \
    bash -e "$TMP/step.sh"
  cd "$REPO"
}

_pin_sha() { sed -n 's/^BATS_PINNED_SHA="\(.*\)"/\1/p' "${REPO}/scripts/lint-shell.sh"; }

@test "AB#661: ci.yml and release.yml run the identical bats install step and it installs the pin" {
  ci_step="$(_install_step "${REPO}/.github/workflows/ci.yml" bats)"
  rel_step="$(_install_step "${REPO}/.github/workflows/release.yml" release)"
  [ -n "$ci_step" ]
  [ "$ci_step" = "$rel_step" ]

  _run_install_step "$(_pin)" "$(_pin_sha)"
  echo "status=$status output=$output"; cat "$TMP/git.log"
  [ "$status" -eq 0 ]
  # It cloned exactly the pinned tag, checked the commit, and only then went on PATH.
  grep -qxF "clone --depth 1 --branch v$(_pin) https://github.com/bats-core/bats-core.git $TMP/rt/bats" "$TMP/git.log"
  grep -qxF -- "-C $TMP/rt/bats rev-parse HEAD" "$TMP/git.log"
  [ "$(cat "$TMP/ghpath")" = "$TMP/rt/bats/bin" ]
}

@test "AB#661: the bats install step fails on a clone whose commit is not the pinned SHA" {
  _run_install_step "$(_pin)" "0000000000000000000000000000000000000000"
  echo "status=$status output=$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"expected $(_pin_sha) (tag moved?)"* ]]
  # Never put on PATH.
  [ ! -s "$TMP/ghpath" ]
}

@test "AB#661: CI fails the install step when the cloned bats is not the pin" {
  _run_install_step "0.0.1-wrong" "$(_pin_sha)"
  echo "status=$status output=$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"installed 'Bats 0.0.1-wrong' != pinned 'Bats $(_pin)'"* ]]
  [ ! -s "$TMP/ghpath" ]
}

# --- run-clean: the version check comes first; its own failures are not 65 ----

# _pinned_bin <version> — a dir with ONLY a fake bats reporting <version>; it is
# prepended to the real PATH (run-clean needs the real git).
_pinned_bin() {
  mkdir -p "$TMP/pinbin"
  printf '#!/usr/bin/env bash\necho "Bats %s"\n' "$1" >"$TMP/pinbin/bats"
  chmod +x "$TMP/pinbin/bats"
  printf '%s' "$TMP/pinbin"
}

@test "AB#661: run-clean refuses a wrong bats before it clones anything" {
  run env PATH="$(_pinned_bin 0.0.1-wrong):$PATH" bash "$BAR" run-clean "$REPO"
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"CONFIGURATION ERROR"* ]]
  [[ "$output" != *"### clean-clone: cloning"* ]]
}

@test "AB#661: run-clean maps a failed clone to exit 73 not 65" {
  src="$TMP/src"; mkdir -p "$src"
  git init -q "$src"
  git -C "$src" config user.email t@e.test
  git -C "$src" config user.name Tester
  git -C "$src" config commit.gpgsign false
  printf 'x\n' >"$src/f.txt"; git -C "$src" add -A; git -C "$src" commit -q -m init
  # A git that answers rev-parse but refuses to clone.
  realgit="$(command -v git)"
  printf '#!/usr/bin/env bash\nfor a in "$@"; do [ "$a" = clone ] && exit 128; done\nexec "%s" "$@"\n' "$realgit" \
    >"$(_pinned_bin "$(_pin)")/git"
  chmod +x "$TMP/pinbin/git"
  run env PATH="$TMP/pinbin:$PATH" bash "$BAR" run-clean "$src"
  echo "status=$status output=$output"
  [ "$status" -eq 73 ]
  [[ "$output" == *"clone of '"* ]]
}

# --- the pin is found wherever the bar is invoked from ------------------------

@test "AB#661: the bar runs its subcommand when bash resolves the script from PATH" {
  bin="$(_pinned_bin "0.0.1-wrong")"
  mkdir -p "$TMP/elsewhere"
  cd "$TMP/elsewhere"
  # A slash-less script name that is NOT in $PWD: bash finds it on PATH, and
  # then BASH_SOURCE is a full path while $0 is the bare name. The bar must
  # still EXECUTE (here: refuse the wrong bats), never silently exit 0.
  run env PATH="${REPO}/scripts/drain:${bin}:$PATH" bash verification-bar.sh bats-version-check
  cd "$REPO"
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"CONFIGURATION ERROR"* ]]
}

@test "AB#661: an exported CDPATH does not misdirect the bar pin lookup" {
  bin="$(_pinned_bin "$(_pin)")"
  # A CDPATH entry that ALSO has a scripts/drain: an unguarded `cd scripts/drain`
  # would go there (and print it into the captured directory).
  mkdir -p "$TMP/cdp/scripts/drain"
  cd "$REPO"
  run env CDPATH="$TMP/cdp" PATH="${bin}:$PATH" bash scripts/drain/verification-bar.sh bats-version-check
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"bats OK: Bats $(_pin)"* ]]
}

@test "AB#661: the bar names its canonical pin file when reached through a symlinked path" {
  bin="$(_bar_bin)"
  _stub_bats "0.0.1-wrong"
  # Reach the bar through a symlink to the checkout -- the same shape as a clean
  # clone under macOS /var -> /private/var.
  ln -s "$REPO" "$TMP/link"
  run env -i PATH="$bin" bash "$TMP/link/scripts/drain/verification-bar.sh" bats-version-check
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *" in $(cd "${REPO}/scripts" && pwd -P)/lint-shell.sh"* ]]
  [[ "$output" != *"$TMP/link/"* ]]
}

@test "AB#661: release.yml installs the pinned bats before it tags and publishes" {
  run ruby -ryaml -e '
    steps = YAML.load_file(ARGV[0])["jobs"]["release"]["steps"]
    names = steps.map { |s| s["name"] }
    i = names.index("Install pinned bats")
    t = names.index("Tag and publish release")
    abort("missing step: install=#{i.inspect} publish=#{t.inspect}") unless i && t
    abort("install (#{i}) is not before publish (#{t})") unless i < t
    abort("the two steps run under different if: conditions") unless steps[i]["if"] == steps[t]["if"]
    puts "install #{i} < publish #{t}"' "${REPO}/.github/workflows/release.yml"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
}

@test "AB#661: the bar error names the pin value and its absolute source file" {
  bin="$(_bar_bin)"
  _stub_bats "0.0.1-wrong"
  run env -i PATH="$bin" bash "$BAR" bats-version-check
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
  # The bar names its pin file canonically (`pwd -P`), whatever spelling of the
  # checkout path it was reached through (/var vs /private/var in a clean clone).
  [[ "$output" == *"BATS_PINNED=\"$(_pin)\" in $(cd "${REPO}/scripts" && pwd -P)/lint-shell.sh"* ]]
}

# ---------------------------------------------------------------------------
# AB#883 — one bar per host. Two drains on one machine must not run two full
# bars at once: the bar's timing-bound tests then fail on a HOST condition. The
# lock is a kernel flock(2) on setup's VBAR_LOCK_FILE (never the real
# /tmp/claude one). Every wait below is bounded and synchronised on files, never
# on wall-clock timing, and every process a test backgrounds is killed (with its
# process group) in teardown, even when an assertion fails first.
# ---------------------------------------------------------------------------

# _lock_bin — a dir with ONLY the pinned stub bats, prepended to the real PATH
# (the lock needs python3, find, mkdir, mv, date). A suite run logs
# "<BAR_TAG> begin" and "<BAR_TAG> end" to $TMP/order.log and, while
# $TMP/hold-<BAR_TAG> exists, blocks (bounded, ~120s) so the test decides when
# the holding bar finishes. With LOCK_PROBE set it also logs, from INSIDE the
# suite: whether fd 9 reached it, the lock's state, the holder info and
# VBAR_LOCK_HELD.
_lock_bin() {
  mkdir -p "$TMP/lockbin"
  cat >"$TMP/lockbin/bats" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then echo "Bats $(_pin)"; exit 0; fi
echo "\${BAR_TAG:-?} begin" >>"$TMP/order.log"
if [ -n "\${LOCK_PROBE:-}" ]; then
  if { : >&9; } 2>/dev/null; then echo "fd9=open"; else echo "fd9=closed"; fi >>"$TMP/probe.log"
  echo "lock=\$(python3 -I -c "\$LOCK_STATE_PY" "\$LOCK_PROBE" 2>&1)" >>"$TMP/probe.log"
  { cat "\$LOCK_PROBE.info" || echo "info=absent"; } >>"$TMP/probe.log" 2>&1
  echo "held=\${VBAR_LOCK_HELD:-unset}" >>"$TMP/probe.log"
fi
n=0
while [ -e "$TMP/hold-\${BAR_TAG:-?}" ] && [ "\$n" -lt 1200 ]; do sleep 0.1; n=\$((n + 1)); done
echo "\${BAR_TAG:-?} end" >>"$TMP/order.log"
exit 0
EOF
  chmod +x "$TMP/lockbin/bats"
  printf '%s' "$TMP/lockbin"
}

# Prints "held" when a NEW open file description cannot take the flock on
# argv[1] right now, "free" when it can (taken and dropped at once), "absent"
# when there is no such file. Exported so the stub suite can use it too.
LOCK_STATE_PY='
import fcntl, os, sys
try:
    fd = os.open(sys.argv[1], os.O_RDONLY)
except OSError:
    print("absent"); sys.exit(0)
try:
    fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
except OSError:
    print("held"); sys.exit(0)
print("free")'
export LOCK_STATE_PY

_lock_state() { python3 -I -c "$LOCK_STATE_PY" "${1:-$VBAR_LOCK_FILE}"; }

# _lock_repo <name> — a fake repo like _fake_repo, at its own path (so two bars
# are distinguishable); prints its canonical path.
_lock_repo() {
  local r="$TMP/$1"
  mkdir -p "$r/scripts" "$r/tests/requirements" "$r/tests/harness"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$r/scripts/lint-shell.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$r/scripts/validate-config.sh"
  : >"$r/tests/requirements/req-1.bats"
  : >"$r/tests/harness/h.bats"
  (cd "$r" && pwd -P)
}

# _wait_for <file> <fixed-string> — poll (bounded, ~60s) until <file> holds it.
_wait_for() {
  local n=0
  until grep -qF -- "$2" "$1" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -ge 600 ]; then
      echo "timed out waiting for '$2' in $1:"; cat "$1" 2>/dev/null
      return 1
    fi
    sleep 0.1
  done
}

# _wait_exit <pid> — wait (bounded, ~60s) for a background pid to end; its exit
# status lands in WAIT_RC. A pid that never ends fails the test, never hangs it.
_wait_exit() {
  local n=0
  while kill -0 "$1" 2>/dev/null; do
    n=$((n + 1))
    if [ "$n" -ge 600 ]; then echo "pid $1 did not exit"; return 1; fi
    sleep 0.1
  done
  WAIT_RC=0; wait "$1" || WAIT_RC=$?
}

# _bg <outfile> <cmd>... — start <cmd> in the background in its OWN process
# group (job control on just for the fork, so SIGINT is not ignored in it and
# teardown can kill the whole group); its pid is BG_LAST.
_bg() {
  local out="$1"; shift
  set -m
  "$@" >"$out" 2>&1 3>&- &
  BG_LAST=$!
  set +m
  BG_PGIDS+=("$BG_LAST")
}

# _hold [<info-line>] — ANOTHER holder: a python process in its own group that
# takes the flock on $VBAR_LOCK_FILE (creating it), writes <info-line> ("{pid}"
# becomes its pid) as the holder info, says "ready", and sleeps (bounded, 300s).
_hold() {
  _bg "$TMP/holder.out" python3 -I -c '
import fcntl, os, sys, time
fd = os.open(sys.argv[1], os.O_RDONLY | os.O_CREAT, 0o600)
fcntl.flock(fd, fcntl.LOCK_EX)
if sys.argv[2]:
    with open(sys.argv[1] + ".info", "w") as f:
        f.write(sys.argv[2].replace("{pid}", str(os.getpid())) + "\n")
print("ready", flush=True)
time.sleep(300)' "$VBAR_LOCK_FILE" "${1:-}"
  HOLDER="$BG_LAST"
  _wait_for "$TMP/holder.out" ready
}

# _dead_pid — the pid of a process that has exited and been reaped.
_dead_pid() {
  local p
  ( exit 0 ) &
  p=$!
  wait "$p" || true
  printf '%s' "$p"
}

_skip_if_root() {
  if [ "$(id -u)" -eq 0 ]; then skip "root ignores the permission this test relies on"; fi
}

@test "AB#883: two concurrent bars serialize, and the second names the holder" {
  bin="$(_lock_bin)"
  a="$(_lock_repo repo-a)"
  b="$(_lock_repo repo-b)"
  : >"$TMP/order.log"
  : >"$TMP/hold-A"
  _bg "$TMP/a.out" env BAR_TAG=A PATH="$bin:$PATH" bash "$BAR" run "$a"
  apid="$BG_LAST"
  _wait_for "$TMP/order.log" "A begin"

  # A holds the lock and has said who it is: pid, host, start, tree.
  [ "$(_lock_state)" = "held" ]
  info="$(cat "$VBAR_LOCK_FILE.info")"
  echo "info=$info"
  [[ "$info" == "pid=$apid host="*" since="*" path=$a" ]]

  # B's wait is bounded (~2 min) only so a release regression fails, not hangs.
  _bg "$TMP/b.out" env BAR_TAG=B VBAR_LOCK_MAX_POLLS=240 PATH="$bin:$PATH" bash "$BAR" run "$b"
  bpid="$BG_LAST"
  # B waits, and says on whom (A's pid and tree).
  _wait_for "$TMP/b.out" "held by: pid=$apid "
  grep -qF "path=$a" "$TMP/b.out"
  # …and has not started a single suite while A holds the lock.
  [ -z "$(grep 'B begin' "$TMP/order.log" || true)" ]

  rm -f "$TMP/hold-A"
  _wait_exit "$apid"; arc="$WAIT_RC"
  _wait_exit "$bpid"; brc="$WAIT_RC"
  echo "A: rc=$arc"; cat "$TMP/a.out"; echo "B: rc=$brc"; cat "$TMP/b.out"; cat "$TMP/order.log"
  [ "$arc" -eq 0 ]
  [ "$brc" -eq 0 ]
  grep -qF "### BAR GREEN ###" "$TMP/b.out"
  grep -qF "acquired after waiting" "$TMP/b.out"
  # Strictly one after the other: both of A's steps, then both of B's.
  [ "$(tr '\n' ',' <"$TMP/order.log")" = "A begin,A end,A begin,A end,B begin,B end,B begin,B end," ]
  # Released, and the lock FILE is never deleted (that would let two holders
  # lock two different inodes); the holder info is tidied away.
  [ "$(_lock_state)" = "free" ]
  [ -f "$VBAR_LOCK_FILE" ]
  [ ! -e "$VBAR_LOCK_FILE.info" ]
}

@test "AB#883: a free lock is simply taken -- no wait banner" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  [[ "$output" != *"waiting for the host-wide bar lock"* ]]
  [[ "$output" != *"acquired after waiting"* ]]
  [[ "$output" != *"UNSERIALIZED"* ]]
}

@test "AB#883: a holder killed with SIGKILL releases the lock -- the kernel does it, with nothing to reclaim" {
  bin="$(_lock_bin)"
  a="$(_lock_repo repo-a)"
  b="$(_lock_repo repo-b)"
  : >"$TMP/order.log"
  : >"$TMP/hold-A"
  : >"$TMP/hold-B"
  _bg "$TMP/a.out" env BAR_TAG=A PATH="$bin:$PATH" bash "$BAR" run "$a"
  apid="$BG_LAST"
  _wait_for "$TMP/order.log" "A begin"
  _bg "$TMP/b.out" env BAR_TAG=B VBAR_LOCK_MAX_POLLS=240 PATH="$bin:$PATH" bash "$BAR" run "$b"
  bpid="$BG_LAST"
  _wait_for "$TMP/b.out" "held by: pid=$apid "

  # SIGKILL the holding bar's shell ALONE: no trap runs. Its suite (the stub,
  # still blocked on hold-A) keeps running -- and must not keep the lock, since
  # the bar starts its suites with fd 9 closed.
  kill -KILL "$apid"
  _wait_for "$TMP/order.log" "B begin"
  # B got the lock while A's orphaned suite was still running.
  [ -z "$(grep 'A end' "$TMP/order.log" || true)" ]
  # A's holder info is now stale, and that is all it is.
  rm -f "$TMP/hold-A" "$TMP/hold-B"
  _wait_exit "$bpid"
  echo "B: rc=$WAIT_RC"; cat "$TMP/b.out"; cat "$TMP/order.log"
  [ "$WAIT_RC" -eq 0 ]
  grep -qF "### BAR GREEN ###" "$TMP/b.out"
  [ "$(_lock_state)" = "free" ]
}

@test "AB#883: a live holder is waited on; with a budget the bar gives up with 75 and tests nothing" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  : >"$TMP/order.log"
  _hold "pid={pid} host=elsewhere since=2026-01-01T00:00:00Z path=/live/tree"
  VBAR_LOCK_MAX_POLLS=2 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 75 ]
  [[ "$output" == *"waiting for the host-wide bar lock $VBAR_LOCK_FILE"* ]]
  [[ "$output" == *"held by: pid=$HOLDER host=elsewhere since=2026-01-01T00:00:00Z path=/live/tree"* ]]
  [[ "$output" != *"info may be stale"* ]]
  [[ "$output" == *"nothing was tested"* ]]
  [ ! -s "$TMP/order.log" ]
  [ "$(_lock_state)" = "held" ]
}

@test "AB#883: stale holder info (its pid is gone) is labelled stale and decides nothing" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  dead="$(_dead_pid)"
  # A holder that wrote no info, beside a stale info file from a SIGKILLed one.
  _hold ""
  printf 'pid=%s host=gone since=2026-01-01T00:00:00Z path=/gone/tree\n' "$dead" >"$VBAR_LOCK_FILE.info"
  VBAR_LOCK_MAX_POLLS=2 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  # Still waited: the info file is display, never evidence the lock is free.
  [ "$status" -eq 75 ]
  [[ "$output" == *"held by: pid=$dead host=gone"*"(info may be stale: pid $dead is not running)"* ]]

  # The same stale file with the lock FREE: taken at once, the file replaced.
  kill -TERM "$HOLDER"; _wait_exit "$HOLDER"
  LOCK_PROBE="$VBAR_LOCK_FILE" run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 0 ]
  [[ "$output" != *"waiting for the host-wide bar lock"* ]]
  grep -qE "^pid=[0-9]+ host=.* path=${repo}\$" "$TMP/probe.log"
  [ -z "$(grep -F "pid=$dead " "$TMP/probe.log" || true)" ]
}

@test "AB#883: the lock is held while the bar runs and released when the bar fails" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  # The lint step (the bar's first) records the lock's state, then FAILS.
  printf '#!/usr/bin/env bash\npython3 -I -c "$LOCK_STATE_PY" "%s" >>"%s/probe.log"\nexit 1\n' \
    "$VBAR_LOCK_FILE" "$TMP" >"$repo/scripts/lint-shell.sh"
  run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 1 ]
  grep -qx "held" "$TMP/probe.log"
  [ "$(_lock_state)" = "free" ]
  [ ! -e "$VBAR_LOCK_FILE.info" ]
}

@test "AB#883: the lock is released when the running bar is TERMinated (exit 143)" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  : >"$TMP/order.log"
  : >"$TMP/hold-A"
  _bg "$TMP/a.out" env BAR_TAG=A PATH="$bin:$PATH" bash "$BAR" run "$repo"
  apid="$BG_LAST"
  _wait_for "$TMP/order.log" "A begin"
  [ "$(_lock_state)" = "held" ]
  kill -TERM "$apid"
  _wait_exit "$apid"
  echo "rc=$WAIT_RC"; cat "$TMP/a.out"
  [ "$WAIT_RC" -eq 143 ]
  # Free although the suite (hold-A still present) is still running.
  [ "$(_lock_state)" = "free" ]
  rm -f "$TMP/hold-A"
}

@test "AB#883: the lock is released when the running bar is INTerrupted like a Ctrl-C (exit 130)" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  : >"$TMP/order.log"
  : >"$TMP/hold-A"
  _bg "$TMP/a.out" env BAR_TAG=A PATH="$bin:$PATH" bash "$BAR" run "$repo"
  apid="$BG_LAST"
  _wait_for "$TMP/order.log" "A begin"
  [ "$(_lock_state)" = "held" ]
  # Ctrl-C signals the whole foreground process group: the bar and its suite.
  kill -INT -- "-$apid"
  _wait_exit "$apid"
  echo "rc=$WAIT_RC"; cat "$TMP/a.out"
  [ "$WAIT_RC" -eq 130 ]
  [ "$(_lock_state)" = "free" ]
  [ -z "$(grep -F 'A end' "$TMP/order.log" || true)" ]
}

@test "AB#883: a bar interrupted while WAITING exits 130/143 and leaves the holder's lock alone" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  : >"$TMP/order.log"
  _hold "pid={pid} host=elsewhere since=2026-01-01T00:00:00Z path=/live/tree"
  _bg "$TMP/w.out" env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  wpid="$BG_LAST"
  _wait_for "$TMP/w.out" "held by: pid=$HOLDER "
  kill -INT -- "-$wpid"
  _wait_exit "$wpid"
  echo "rc=$WAIT_RC"; cat "$TMP/w.out"
  [ "$WAIT_RC" -eq 130 ]
  [ ! -s "$TMP/order.log" ]
  [ "$(_lock_state)" = "held" ]
  [ -n "$(grep -F "pid=$HOLDER " "$VBAR_LOCK_FILE.info")" ]
}

@test "AB#883: a caller that holds the lock (VBAR_LOCK_HELD=1) is not made to wait on it" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  _hold "pid={pid} host=h since=2026-01-01T00:00:00Z path=/the/queue"
  VBAR_LOCK_HELD=1 VBAR_LOCK_MAX_POLLS=2 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already held by the caller"* ]]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  [[ "$output" != *"waiting for the host-wide bar lock"* ]]
  # The caller's lock is the caller's to release.
  [ "$(_lock_state)" = "held" ]
}

@test "AB#883: the suites run with the lock held, are told so, and do NOT inherit its descriptor" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  LOCK_PROBE="$VBAR_LOCK_FILE" run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 0 ]
  # Held during the suites, by this bar, for this tree…
  grep -qx "lock=held" "$TMP/probe.log"
  grep -qE "^pid=[0-9]+ host=.* since=.* path=${repo}\$" "$TMP/probe.log"
  # …what runs INSIDE them is told so (a nested bar or queue never waits)…
  grep -qx "held=1" "$TMP/probe.log"
  # …and never holds fd 9: a process a suite leaves running cannot keep it.
  grep -qx "fd9=closed" "$TMP/probe.log"
  [ -z "$(grep -x 'fd9=open' "$TMP/probe.log" || true)" ]
  [ "$(_lock_state)" = "free" ]
}

@test "AB#883: run-clean takes the same host lock and names the source tree" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  git -C "$repo" init -q
  git -C "$repo" config user.email t@e.test
  git -C "$repo" config user.name Tester
  git -C "$repo" config commit.gpgsign false
  git -C "$repo" add -A
  git -C "$repo" commit -q -m init
  LOCK_PROBE="$VBAR_LOCK_FILE" run env PATH="$bin:$PATH" bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 0 ]
  grep -qx "lock=held" "$TMP/probe.log"
  grep -qF " path=${repo} (clean clone)" "$TMP/probe.log"
  [ "$(_lock_state)" = "free" ]
}

@test "AB#883: python3 runs isolated (-I) -- a module planted in the tree cannot hijack the lock" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  # The bar takes the lock with its cwd IN the tree under test; without -I a
  # tree's fcntl.py/errno.py would be imported instead of the standard library.
  printf 'import sys\nsys.exit(99)\n' >"$repo/fcntl.py"
  printf 'import sys\nsys.exit(99)\n' >"$repo/errno.py"
  LOCK_PROBE="$VBAR_LOCK_FILE" PYTHONPATH="$repo" \
    run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 0 ]
  [[ "$output" != *"UNSERIALIZED"* ]]
  grep -qx "lock=held" "$TMP/probe.log"
}

@test "AB#883: no python3, or a failing one, fails OPEN -- the bar warns and runs UNSERIALIZED" {
  # Absent: the resolved interpreter is "none" (a PATH without python3).
  run bash -c '
    source "$1" >/dev/null 2>&1
    _VBAR_PYTHON=none
    rc=0; _vbar_lock_acquire "t" 2 || rc=$?
    echo "rc=$rc held=${VBAR_LOCK_HELD:-unset} holding=${_VBAR_LOCK_HOLDING:-none}"
  ' _ "$BAR"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"python3 is not on PATH"*"running UNSERIALIZED"* ]]
  [[ "$output" == *"rc=0 held=1 holding=none"* ]]
  [ ! -e "$VBAR_LOCK_FILE" ]

  # Present but failing for any reason other than "held".
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  printf '#!/bin/sh\necho "broken python" >&2\nexit 1\n' >"$bin/python3"
  chmod +x "$bin/python3"
  run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"the python3 flock helper failed (exit 1)"*"running UNSERIALIZED"* ]]
  [[ "$output" == *"### BAR GREEN ###"* ]]
}

@test "AB#883: the default lock is /tmp/claude/verification-bar.lock, and an unsafe directory fails OPEN untouched" {
  run bash -c 'source "$1" >/dev/null 2>&1; unset VBAR_LOCK_FILE; _vbar_lock_path' _ "$BAR"
  [ "$status" -eq 0 ]
  [ "$output" = "/tmp/claude/verification-bar.lock" ]

  # The default root is redirected (an internal, not an env knob) so the real
  # /tmp/claude is never touched. Each case: acquire, report, release.
  _root_case() {
    run bash -c '
      source "$1" >/dev/null 2>&1
      unset VBAR_LOCK_FILE
      _VBAR_LOCK_ROOT="$2"
      rc=0; _vbar_lock_acquire "t" 2 || rc=$?
      echo "rc=$rc held=${VBAR_LOCK_HELD:-unset} holding=${_VBAR_LOCK_HOLDING:-none}"
      [ -n "${_VBAR_LOCK_HOLDING:-}" ] && cat "$_VBAR_LOCK_HOLDING.info"
      _vbar_lock_release
    ' _ "$BAR" "$1"
    echo "$1: $output"
  }

  # Absent: created 0700, the lock taken inside it and released.
  _root_case "$TMP/fresh-root"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rc=0 held=1 holding=$TMP/fresh-root/verification-bar.lock"* ]]
  [[ "$output" == *"pid="*" path=t"* ]]
  [[ "$(ls -ld "$TMP/fresh-root")" == drwx------* ]]
  [ -f "$TMP/fresh-root/verification-bar.lock" ]
  [ ! -e "$TMP/fresh-root/verification-bar.lock.info" ]

  # A symlink: never followed.
  mkdir -p "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$TMP/link-root"
  _root_case "$TMP/link-root"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$TMP/link-root is a symlink; running UNSERIALIZED"* ]]
  [[ "$output" == *"rc=0 held=1 holding=none"* ]]
  [ -z "$(ls -A "$TMP/elsewhere")" ]

  # Not a directory.
  echo x >"$TMP/file-root"
  _root_case "$TMP/file-root"
  [ "$status" -eq 0 ]
  [[ "$output" == *"is not a directory and cannot be created; running UNSERIALIZED"* ]]
  [ "$(cat "$TMP/file-root")" = "x" ]

  # Writable by group, by other, or sticky world-writable like /tmp itself:
  # someone else could swap names in it.
  for mode in 775 757 1777; do
    mkdir -p "$TMP/open-$mode"
    chmod "$mode" "$TMP/open-$mode"
    _root_case "$TMP/open-$mode"
    [ "$status" -eq 0 ]
    [[ "$output" == *"$TMP/open-$mode is writable by group or other; running UNSERIALIZED"* ]]
    [[ "$output" == *"rc=0 held=1 holding=none"* ]]
    [ -z "$(ls -A "$TMP/open-$mode")" ]
  done

  # Owned by another user (root's /): never used. Not runnable as root, where /
  # IS this user's.
  if [ "$(id -u)" -ne 0 ]; then
    _root_case "/"
    [ "$status" -eq 0 ]
    [[ "$output" == *"/ is owned by another user; running UNSERIALIZED"* ]]
    [[ "$output" == *"rc=0 held=1 holding=none"* ]]
    [ ! -e "/verification-bar.lock" ]
  fi
}

@test "AB#883: a symlink or a non-file at the lock path is never followed or used; the bar runs UNSERIALIZED" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  echo "precious" >"$TMP/target"
  ln -s "$TMP/target" "$TMP/link.lock"
  ln -s "$TMP/nowhere" "$TMP/dangling.lock"
  mkdir "$TMP/dir.lock"

  VBAR_LOCK_FILE="$TMP/link.lock" run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "link: status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$TMP/link.lock is a symlink, not a lock this user created (not followed)"*"running UNSERIALIZED"* ]]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  [ -L "$TMP/link.lock" ]
  [ "$(cat "$TMP/target")" = "precious" ]
  [ ! -e "$TMP/target.info" ]
  [ ! -e "$TMP/link.lock.info" ]

  # A dangling symlink: nothing is created at its target.
  VBAR_LOCK_FILE="$TMP/dangling.lock" run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "dangling: status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"is a symlink"*"running UNSERIALIZED"* ]]
  [ ! -e "$TMP/nowhere" ]

  # A directory: not a lock file.
  VBAR_LOCK_FILE="$TMP/dir.lock" run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "dir: status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"not a readable regular file owned by this user"*"running UNSERIALIZED"* ]]
  [ -d "$TMP/dir.lock" ]
}

@test "AB#883: the lock file is never written, and the holder info never through a symlink" {
  echo "precious-1" >"$TMP/target-1"
  echo "precious-2" >"$TMP/target-2"
  echo "old content" >"$VBAR_LOCK_FILE"
  run bash -c '
    source "$1" >/dev/null 2>&1
    pid="${BASHPID:-$$}"
    ln -s "$2" "$VBAR_LOCK_FILE.info"
    ln -s "$3" "$VBAR_LOCK_FILE.info.$pid"
    _vbar_lock_acquire "the tree" 0 || exit 9
    [ -L "$VBAR_LOCK_FILE.info" ] && echo "info=symlink" || echo "info=$(cat "$VBAR_LOCK_FILE.info")"
    _vbar_lock_release
    [ -e "$VBAR_LOCK_FILE.info" ] && echo "info-left" || echo "info-gone"
  ' _ "$BAR" "$TMP/target-1" "$TMP/target-2"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"info=pid="*" path=the tree"* ]]
  [[ "$output" == *"info-gone"* ]]
  [ "$(cat "$TMP/target-1")" = "precious-1" ]
  [ "$(cat "$TMP/target-2")" = "precious-2" ]
  # The lock file is opened read-only: never truncated or written.
  [ "$(cat "$VBAR_LOCK_FILE")" = "old content" ]
}

@test "AB#883: fd 9 already open in the caller fails OPEN rather than clobbering it" {
  run bash -c '
    source "$1" >/dev/null 2>&1
    exec 9</dev/null
    rc=0; _vbar_lock_acquire "t" 2 || rc=$?
    echo "rc=$rc held=${VBAR_LOCK_HELD:-unset} holding=${_VBAR_LOCK_HOLDING:-none}"
  ' _ "$BAR"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"fd 9, which the host bar lock uses, is already open"*"running UNSERIALIZED"* ]]
  [[ "$output" == *"rc=0 held=1 holding=none"* ]]
}

@test "AB#883: release withdraws the VBAR_LOCK_HELD it exported, so the next acquire really takes the lock" {
  # The queue takes and releases the lock once per gate set in ONE process.
  run bash -c '
    source "$1" >/dev/null 2>&1
    _vbar_lock_acquire "first" 2 || exit 9
    echo "1: held=${VBAR_LOCK_HELD:-unset} holding=${_VBAR_LOCK_HOLDING:-none}"
    _vbar_lock_release
    echo "1 released: held=${VBAR_LOCK_HELD:-unset}"
    _vbar_lock_acquire "second" 2 || exit 9
    echo "2: holding=${_VBAR_LOCK_HOLDING:-none} state=$(python3 -I -c "$LOCK_STATE_PY" "$VBAR_LOCK_FILE")"
    _vbar_lock_release
  ' _ "$BAR"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"1: held=1 holding=$VBAR_LOCK_FILE"* ]]
  [[ "$output" == *"1 released: held=unset"* ]]
  [[ "$output" == *"2: holding=$VBAR_LOCK_FILE state=held"* ]]
  [[ "$output" != *"already held by the caller"* ]]
}

@test "AB#883: a relative VBAR_LOCK_FILE is the one beside where the bar STARTED, not inside the tree" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  mkdir -p "$TMP/start"
  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$TMP/start" \
    VBAR_LOCK_FILE=rel.lock LOCK_PROBE="$TMP/start/rel.lock" PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 0 ]
  grep -qx "lock=held" "$TMP/probe.log"
  grep -qE "^pid=[0-9]+ host=.* path=${repo}\$" "$TMP/probe.log"
  [ -f "$TMP/start/rel.lock" ]
  [ ! -e "$repo/rel.lock" ]
}

@test "AB#883: the bar's EXIT trap composes with a sourcing caller's instead of replacing it" {
  run bash -c '
    source "$1" >/dev/null 2>&1
    trap "echo CALLER-EXIT" EXIT
    # In a subshell the caller'"'"'s handler does not run, so it is not composed in.
    ( _vbar_install_traps; trap -p EXIT | sed "s/^/sub: /" )
    _vbar_lock_acquire "t" 2 || exit 9
    _vbar_install_traps
    _vbar_install_traps
    trap -p EXIT
    exit 0
  ' _ "$BAR"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"trap -- '_vbar_cleanup; echo CALLER-EXIT' EXIT"* ]]
  [[ "$output" == *"sub: trap -- '_vbar_cleanup' EXIT"* ]]
  [ "$(grep -c '^CALLER-EXIT$' <<<"$output")" -eq 1 ]
  [ "$(_lock_state)" = "free" ]
  [ ! -e "$VBAR_LOCK_FILE.info" ]
}

# ---------------------------------------------------------------------------
# AB#793 — per-file bats timing is OPT-IN and for run-clean ONLY: with
# VBAR_TIMING=1, run-clean ends its log with one table of per-file bats test
# time over every bats step, slowest first. Without it -- and ALWAYS under
# `run`, the queue gate's mode, whatever VBAR_TIMING says -- the bar runs its
# bats steps with the untimed arguments, makes no timing dir, runs no probe and
# prints no table. The stub bats below writes the JUnit report bats-core writes
# for `--report-formatter junit --output <dir>`, naming each file the way bats
# does (relative to the directory of the FIRST .bats argument when inside it,
# absolute otherwise), with times from $TMP/times. The last tests run the real
# pinned bats.
# ---------------------------------------------------------------------------

# _serial_args — the serial-sensitive step's exact bats arguments with timing
# off: the bar's one list (`bats-serial-files`, AB#962), space-joined in order.
_serial_args() {
  local s
  s="$(bash "$BAR" bats-serial-files)"
  printf '%s' "${s//$'\n'/ }"
}

# _skip_unless_report_writer — skip where this host cannot write through a
# process substitution (a sandbox denying /dev/fd/N): the bar's own probe then
# turns timing off, so a test that expects a timed table cannot hold. Only the
# tests that need a table use it; the timing-off and fail-open tests do not.
_skip_unless_report_writer() {
  { tee >(cat >/dev/null) </dev/null >/dev/null 2>&1; } 9<&- \
    || skip "this host cannot write through a process substitution (tee >(...)), which timing needs"
}

# _timing_bin — a dir with the stub bats, a tee that logs each call and then
# runs the real one, and a mkdir that fails for a path ending in the name in
# $TMP/mkdir-fails (when that file exists), all prepended to the real PATH (the
# bar needs git, python3, mktemp, awk, sort). A suite run logs its argv to
# $TMP/bats-runs.log, the VBAR_TIMING it sees to $TMP/suite-env.log and its
# TMPDIR's entries to $TMP/tmpdir.log, writes the report when given --output
# (named ${BATS_REPORT_FILENAME:-report.xml}, as bats-core does), then exits 1
# if $TMP/red-on names one of its .bats files, else 0.
_timing_bin() {
  mkdir -p "$TMP/timebin"
  {
    printf '#!/usr/bin/env bash\nSTUB_TMP=%q\nSTUB_PIN=%q\n' "$TMP" "$(_pin)"
    cat <<'EOF'
if [ "$1" = "--version" ]; then echo "Bats $STUB_PIN"; exit 0; fi
echo "$*" >>"$STUB_TMP/bats-runs.log"
echo "VBAR_TIMING=${VBAR_TIMING-<unset>}" >>"$STUB_TMP/suite-env.log"
{ echo "-- TMPDIR during a suite run:"; ls -A "${TMPDIR:-/tmp}" 2>/dev/null; } >>"$STUB_TMP/tmpdir.log" || true
out=""; files=()
while [ $# -gt 0 ]; do
  case "$1" in
    --output) out="$2"; shift 2; continue ;;
    *.bats) files+=("$1") ;;
  esac
  shift
done
if [ -n "$out" ]; then
  base="$(cd "$(dirname "${files[0]}")" && pwd)/"
  {
    echo '<?xml version="1.0" encoding="UTF-8"?>'
    echo '<testsuites time="0">'
    for f in "${files[@]}"; do
      abs="$(cd "$(dirname "$f")" && pwd)/$(basename "$f")"
      t="$(awk -v k="$(basename "$f")" '$1 == k { print $2 }' "$STUB_TMP/times")"
      printf '<testsuite name="%s" tests="2" failures="0" errors="0" skipped="0" time="%s" timestamp="x" hostname="h">\n' \
        "${abs#"$base"}" "${t:-0.001}"
      printf '    <testcase classname="x" name="a" time="0" />\n</testsuite>\n'
    done
    echo '</testsuites>'
  } >"$out/${BATS_REPORT_FILENAME:-report.xml}"   # as bats-core 1.13.0 names it
fi
for f in "${files[@]}"; do
  if [ -f "$STUB_TMP/red-on" ] && [ "$(basename "$f")" = "$(cat "$STUB_TMP/red-on")" ]; then exit 1; fi
done
exit 0
EOF
  } >"$TMP/timebin/bats"
  printf '#!/bin/sh\necho tee >>%q\nexec %q "$@"\n' "$TMP/tee.log" "$(command -v tee)" >"$TMP/timebin/tee"
  printf '#!/bin/sh\nif [ -f %q ]; then for a in "$@"; do case "$a" in */"$(cat %q)") exit 1 ;; esac; done; fi\nexec %q "$@"\n' \
    "$TMP/mkdir-fails" "$TMP/mkdir-fails" "$(command -v mkdir)" >"$TMP/timebin/mkdir"
  chmod +x "$TMP/timebin/bats" "$TMP/timebin/tee" "$TMP/timebin/mkdir"
  mkdir -p "$TMP/tmpd"
  printf '%s' "$TMP/timebin"
}

# _timing_repo [<dir>] — a fake repo with two more pool files than _fake_repo,
# the per-file times the stub reports, and one commit (run-clean clones it).
# The serial-sensitive step's three files need not exist for the stub; the
# REQ-710 timing file must, because the bar's pool `find` picks it up (AB#881),
# so a bar that ran it serially again would move its row in the partial table.
# "3" (no fraction) and the 12.5/3/30.001 spread catch an integer-only or
# lexical sort.
_timing_repo() {
  local r="${1:-$TMP/repo}"
  mkdir -p "$r/scripts" "$r/tests/requirements" "$r/tests/harness"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$r/scripts/lint-shell.sh"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$r/scripts/validate-config.sh"
  : >"$r/tests/requirements/req-1.bats"
  : >"$r/tests/harness/h.bats"
  : >"$r/tests/harness/slow.bats"
  : >"$r/tests/harness/gate-hooks-req-710-timing.bats"
  printf '%s\n' "req-286.bats 0.500" "req-323.bats 7.250" "port-conformance.bats 3" \
    "gate-hooks-req-710-timing.bats 1.25" \
    "req-1.bats 12.5" "h.bats 0.900" "slow.bats 30.001" >"$TMP/times"
  _timing_commit "$r"
  (cd "$r" && pwd -P)
}

# _timing_commit <repo> — (re)commit everything in <repo>.
_timing_commit() {
  [ -d "$1/.git" ] || git -C "$1" init -q
  git -C "$1" config user.email t@e.test
  git -C "$1" config user.name Tester
  git -C "$1" config commit.gpgsign false
  git -C "$1" add -A
  git -C "$1" commit -q -m "fixture" >/dev/null
}

# The table those times must produce: both steps' files in ONE table, repo-
# relative, slowest first, then the total -- and NOTHING after it.
_expected_table() {
  cat <<'EOF'
### bats timing: per-file test time, slowest first (AB#793) ###
# sum of each file's test durations (bats --timing); setup_file/teardown_file not included
   seconds  tests  file
    30.001      2  tests/harness/slow.bats
    12.500      2  tests/requirements/req-1.bats
     7.250      2  tests/requirements/req-323.bats
     3.000      2  tests/harness/port-conformance.bats
     1.250      2  tests/harness/gate-hooks-req-710-timing.bats
     0.900      2  tests/harness/h.bats
     0.500      2  tests/requirements/req-286.bats
    55.401     14  TOTAL (7 files)
EOF
}

# The table when the pool step (2) ran untimed: step 1's files only, a PARTIAL
# note naming step 2, and a PARTIAL SUM in place of the TOTAL. (A function, not
# a heredoc inside $(...): bash 3.2 mis-parses the quote in "file's" there.)
_expected_partial_table() {
  cat <<'EOF'
### bats timing: per-file test time, slowest first (AB#793) ###
# sum of each file's test durations (bats --timing); setup_file/teardown_file not included
# PARTIAL: no timing from bats step(s) 2 (pool); their files are NOT below, and there is no TOTAL
   seconds  tests  file
     7.250      2  tests/requirements/req-323.bats
     3.000      2  tests/harness/port-conformance.bats
     0.500      2  tests/requirements/req-286.bats
    10.750      6  PARTIAL SUM (3 timed files; NOT the bar total)
EOF
}

# _table_of <text> — the bar log from the timing header to its END.
_table_of() {
  sed -n '/^### bats timing: per-file test time, slowest first (AB#793) ###$/,$p' <<<"$1"
}

# _assert_table <bar-output> <want> — the log ends with exactly <want>.
_assert_table() {
  local got
  got="$(_table_of "$1")"
  [ "$got" = "$2" ] || { printf 'timing table mismatch\n--- want\n%s\n--- got\n%s\n' "$2" "$got"; return 1; }
}

# _assert_untimed_bar — the bar ran exactly as with timing off: two bats steps
# with the untimed arguments (the serial step's verbatim, the pool's the
# host's --jobs args and RELATIVE .bats paths), no --timing/--report-formatter/
# --output anywhere, no timing dir while the suites ran, no probe, no table.
_assert_untimed_bar() {
  local out="$1" bin="$2" par line2 rest files
  [ "$(awk 'END {print NR}' "$TMP/bats-runs.log")" -eq 2 ]
  [ "$(sed -n 1p "$TMP/bats-runs.log")" = "$(_serial_args)" ]
  line2="$(sed -n 2p "$TMP/bats-runs.log")"
  par="$(env PATH="$bin:$PATH" bash "$BAR" bats-jobs-args | tr -d '\n')"
  rest="$line2"
  if [ -n "$par" ]; then
    [[ "$line2" == "$par "* ]] || { echo "pool args do not start with '$par': $line2"; return 1; }
    rest="${line2#"$par "}"
  fi
  files="$(tr ' ' '\n' <<<"$rest" | LC_ALL=C sort | tr '\n' ' ')"
  # the REQ-710 timing file runs in the pool (AB#881), never in the serial step
  [ "$files" = "tests/harness/gate-hooks-req-710-timing.bats tests/harness/h.bats tests/harness/slow.bats tests/requirements/req-1.bats " ] \
    || { echo "pool files: [$files]"; return 1; }
  [ -z "$(grep -E -- '--timing|--report-formatter|--output' "$TMP/bats-runs.log" || true)" ]
  [ -s "$TMP/tmpdir.log" ]
  [ -z "$(grep -F 'vbar-timing.' "$TMP/tmpdir.log" || true)" ]
  [ ! -e "$TMP/tee.log" ]
  [[ "$out" != *"### bats timing:"* ]]
  [[ "$out" != *"VBAR_TIMING"* ]]
}

@test "AB#793: run-clean with VBAR_TIMING=1 ends its log with one per-file timing table over both bats steps, slowest first" {
  _skip_unless_report_writer
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"### clean-clone: ambient core.hooksPath neutralised"* ]]
  # Both bats steps were timed, each into its own report, with every .bats
  # argument absolute (inside the clean clone, not the source repo).
  [ "$(grep -c -- '^--timing --report-formatter junit --output ' "$TMP/bats-runs.log")" -eq 2 ]
  [ -z "$(tr ' ' '\n' <"$TMP/bats-runs.log" | grep -E '\.bats$' | grep -v '^/' || true)" ]
  [ -z "$(grep -F -- "$repo/" "$TMP/bats-runs.log" || true)" ]
  _assert_table "$output" "$(_expected_table)"
  # The verdict comes first; the table is the log's last section.
  [[ "$output" == *"### BAR GREEN ###"*"### bats timing:"* ]]
}

@test "AB#793: run-clean without VBAR_TIMING runs bats untimed, makes no timing dir, runs no probe and prints no table" {
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  run env -u VBAR_TIMING PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  _assert_untimed_bar "$output" "$bin"
  # Only the exact value 1 turns it on.
  rm -f "$TMP/bats-runs.log" "$TMP/tmpdir.log"
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=yes bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  _assert_untimed_bar "$output" "$bin"
}

@test "AB#793: run ignores VBAR_TIMING=1 -- bats runs untimed, no timing dir, no probe, no table" {
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  _assert_untimed_bar "$output" "$bin"
}

@test "AB#793: the queue gate's tracked invocation (scripts/queue-gate.json) ignores VBAR_TIMING=1 -- untimed, no table" {
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  gate="$(jq -r '.gate' "${REPO}/scripts/queue-gate.json")"
  [ -n "$gate" ]
  # As the queue runs it: cwd in the tree under test, the bar from the trusted
  # worktree named by FORGE_QUEUE_REPO, the gate string run by `bash -c` --
  # here with VBAR_TIMING=1 handed through, as FORGE_QUEUE_GATE_ENV could.
  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$repo" \
    FORGE_QUEUE_REPO="$REPO" PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash -c "$gate"
  echo "gate=$gate status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  _assert_untimed_bar "$output" "$bin"
}

@test "AB#793: with VBAR_TIMING=1 a red bats step still ends the log with the table of what ran, and run-clean exits 1" {
  _skip_unless_report_writer
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  echo "slow.bats" >"$TMP/red-on"     # the pool step fails
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"step failed (exit 1)"* ]]
  [[ "$output" != *"### BAR GREEN ###"* ]]
  want="$(_expected_table | sed '2a\
# the bar stopped at a failed step; any bats step after it did not run')"
  _assert_table "$output" "$want"
}

@test "AB#793: with VBAR_TIMING=1 a red serial step leaves the pool unrun, and the table is PARTIAL naming it, with no TOTAL" {
  _skip_unless_report_writer
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  echo "req-323.bats" >"$TMP/red-on"   # the serial step (1) fails; the pool (2) never runs
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 1 ]
  [ "$(awk 'END {print NR}' "$TMP/bats-runs.log")" -eq 1 ]
  want="$(_expected_partial_table | sed 's/step(s) 2 (pool);/step(s) 2 (pool; never ran);/' | sed '3a\
# the bar stopped at a failed step; any bats step after it did not run')"
  _assert_table "$output" "$want"
  [ -z "$(_table_of "$output" | grep -F 'TOTAL (' || true)" ]
}

@test "AB#793: with VBAR_TIMING=1 an inherited BATS_REPORT_FILENAME does not hide the reports -- the table is still full" {
  _skip_unless_report_writer
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  # bats-core names its report after an inherited BATS_REPORT_FILENAME; the bar
  # reads report.xml, so it must not hand an operator's value to its timed bats.
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" BATS_REPORT_FILENAME=junit.xml VBAR_TIMING=1 bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ "$(grep -c -- '^--timing --report-formatter junit --output ' "$TMP/bats-runs.log")" -eq 2 ]
  _assert_table "$output" "$(_expected_table)"
}

@test "AB#793: no suite inherits VBAR_TIMING -- run and the queue gate drop it unread, run-clean after reading it" {
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  # The stub bats logs the VBAR_TIMING each suite run sees: a nested bar a test
  # starts would see the same environment.
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash "$BAR" run "$repo"
  echo "run: status=$status output=$output"
  [ "$status" -eq 0 ]
  gate="$(jq -r '.gate' "${REPO}/scripts/queue-gate.json")"
  [ -n "$gate" ]
  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$repo" \
    FORGE_QUEUE_REPO="$REPO" PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash -c "$gate"
  echo "gate: status=$status output=$output"
  [ "$status" -eq 0 ]
  # run-clean reads it first (timed or, where the report writer cannot work,
  # untimed: either way both suites run).
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash "$BAR" run-clean "$repo"
  echo "run-clean: status=$status output=$output"
  [ "$status" -eq 0 ]
  echo "suite env:"; cat "$TMP/suite-env.log"
  [ "$(awk 'END {print NR}' "$TMP/suite-env.log")" -eq 6 ]
  [ -z "$(grep -vxF 'VBAR_TIMING=<unset>' "$TMP/suite-env.log" || true)" ]
}

@test "AB#793: with VBAR_TIMING=1 where the report writer cannot work, the bar warns, runs every step untimed and green, and the table is PARTIAL with no TOTAL" {
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  # A host that cannot write through a process substitution (a sandbox denying
  # /dev/fd/N): bats' own report writer, `tee >(...)`, would exit 1 there.
  printf '#!/bin/sh\nexit 1\n' >"$bin/tee"
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  [[ "$output" == *"WARNING: VBAR_TIMING=1: this host cannot write through a process substitution"*"every bats step runs untimed"* ]]
  # Both suites still ran, with the untimed arguments.
  [ "$(awk 'END {print NR}' "$TMP/bats-runs.log")" -eq 2 ]
  [ "$(sed -n 1p "$TMP/bats-runs.log")" = "$(_serial_args)" ]
  [ -z "$(grep -E -- '--timing|--report-formatter|--output' "$TMP/bats-runs.log" || true)" ]
  # The table says what it is missing, and claims no total.
  table="$(_table_of "$output")"
  echo "table:"; echo "$table"
  grep -qxF '# PARTIAL: no timing from bats step(s) 1 (serial-sensitive), 2 (pool); their files are NOT below, and there is no TOTAL' <<<"$table"
  [ -z "$(grep -F 'TOTAL (' <<<"$table" || true)" ]
  [ "$(tail -n 1 <<<"$table")" = "     0.000      0  PARTIAL SUM (0 timed files; NOT the bar total)" ]
}

@test "AB#793: with VBAR_TIMING=1 a step whose report dir cannot be made runs untimed, and the table names it as PARTIAL" {
  _skip_unless_report_writer
  bin="$(_timing_bin)"
  repo="$(_timing_repo)"
  echo "step-2" >"$TMP/mkdir-fails"   # the pool step gets no report dir
  run env PATH="$bin:$PATH" TMPDIR="$TMP/tmpd" VBAR_TIMING=1 bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"WARNING: VBAR_TIMING=1: could not create the timing report dir for bats step 2 (pool); it runs untimed"* ]]
  # Step 1 timed; step 2 ran with the untimed arguments.
  [[ "$(sed -n 1p "$TMP/bats-runs.log")" == "--timing --report-formatter junit --output "* ]]
  [ -z "$(sed -n 2p "$TMP/bats-runs.log" | grep -E -- '--timing|--report-formatter|--output' || true)" ]
  _assert_table "$output" "$(_expected_partial_table)"
}

@test "AB#793: with the real pinned bats, run-clean VBAR_TIMING=1 puts every file in the table, repo-relative, the slow one first" {
  [ "$(bats --version 2>/dev/null)" = "Bats $(_pin)" ] || skip "the bar requires the pinned bats on PATH"
  _skip_unless_report_writer
  repo="$(_timing_repo)"   # lint/validate stubs; the real test files below
  quick='@test "quick" {\n  true\n}\n'
  printf "$quick" >"$repo/tests/requirements/req-286.bats"
  printf "$quick" >"$repo/tests/requirements/req-323.bats"
  printf "$quick" >"$repo/tests/harness/port-conformance.bats"
  printf "$quick" >"$repo/tests/harness/gate-hooks-req-710-timing.bats"
  printf "$quick" >"$repo/tests/requirements/req-1.bats"
  printf "$quick" >"$repo/tests/harness/h.bats"
  printf '@test "slow" {\n  sleep 1.5\n}\n' >"$repo/tests/harness/slow.bats"
  _timing_commit "$repo"
  # An operator's BATS_REPORT_FILENAME, which the real bats honours, must not
  # hide the reports from the bar.
  run env BATS_REPORT_FILENAME=junit.xml VBAR_TIMING=1 bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  table="$(_table_of "$output")"
  [ -n "$table" ]
  # Rows: everything after the column header except the TOTAL line.
  rows="$(sed -n '/^   seconds  tests  file$/,$p' <<<"$table" | sed '1d;$d')"
  echo "rows:"; echo "$rows"
  [ "$(awk 'END {print NR}' <<<"$rows")" -eq 7 ]
  [ "$(awk 'NR == 1 {print $3}' <<<"$rows")" = "tests/harness/slow.bats" ]
  awk 'NR == 1 { exit !($1 >= 1.4 && $2 == 1) }' <<<"$rows"
  for f in tests/requirements/req-286.bats tests/requirements/req-323.bats \
           tests/harness/port-conformance.bats tests/harness/gate-hooks-req-710-timing.bats \
           tests/requirements/req-1.bats tests/harness/h.bats; do
    grep -qE "^ +[0-9]+\.[0-9]{3} +1  ${f}\$" <<<"$rows" || { echo "no row for $f"; return 1; }
  done
  [[ "$(tail -n 1 <<<"$table")" == *"  TOTAL (7 files)" ]]
  [ -z "$(grep -F 'PARTIAL' <<<"$table" || true)" ]
}

# AB#1114 — the bar's cleanup runs while its cwd is INSIDE the clone it is about
# to delete (run-clean cd's into $clone/repo). Once that directory is gone every
# later command the trap forks (the timing dir's rm, which only a timed run has)
# starts from a removed cwd, and bash 5.3 warns on stderr: "shell-init: error
# retrieving current directory: getcwd: cannot access parent directories". The
# cleanup must step out of the tree first. This drives _vbar_cleanup directly, so
# it needs no report writer and holds on every host; the same-shaped exit trap
# under a timed run is what failed the six AB#793 tests on macOS.
# DEFERRED: AB#1118 (R1, R3, A1)
@test "AB#1114: the bar's cleanup leaves the clone before removing it, so nothing runs from a removed cwd and stderr stays empty" {
  mkdir -p "$TMP/clone/repo/sub" "$TMP/timing/step-1"
  run bash -c '
    # shellcheck disable=SC1090
    source "$1"
    _VBAR_CLONE="$2/clone"
    _VBAR_TIMING_DIR="$2/timing"
    cd "$2/clone/repo/sub" || exit 90
    _vbar_cleanup 2>"$2/cleanup.err"
    echo "rc=$?"
    # Both trees are gone, and the shell is not left standing in a deleted dir.
    [ ! -e "$2/clone" ] && [ ! -e "$2/timing" ] || { echo "not removed"; exit 91; }
    [ -d . ] || { echo "cwd was removed under the shell"; exit 92; }
    # An external command forked after the cleanup (what a trap would run next).
    rm -rf "$2/never-there" 2>>"$2/cleanup.err"
  ' _ "$BAR" "$TMP"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [ -z "$(cat "$TMP/cleanup.err")" ] || { echo "stderr: $(cat "$TMP/cleanup.err")"; return 1; }
}
