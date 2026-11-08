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
  TMP="$(mktemp -d)"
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

# AB#616 — requirements-rest and harness run in ONE --jobs pool (the harness
# long-pole overlaps the requirements phase), while the serial-sensitive files
# (real-tree writers req-286/req-323 + port-conformance's claim-race timing test)
# run uncontended OUT of the pool. Falsifies a regression to two sequential pools
# and a regression that would drop port-conformance into the contended pool.
# NOTE: these are source-structure guards; the BEHAVIORAL proof (both suites ran,
# a red test still fails the bar) is the run-clean bar itself.
@test "AB#616: the bar runs requirements + harness in a single --jobs pool" {
  # harness files are folded into the requirement suite via find, one bats call
  grep -qE "find tests/harness -name '\*\.bats' ! -name 'port-conformance\.bats'" "$BAR"
  grep -qE 'bats \$\{bats_par\[@\]\+"\$\{bats_par\[@\]\}"\} "\$\{suite\[@\]\}"' "$BAR"
  # the old separate '### bats harness ###' stage must be gone
  ! grep -qE '^\s*echo "### bats harness ###"' "$BAR"
}

@test "AB#616: port-conformance's claim-race test runs OUT of the contended pool" {
  # it runs in the serial-sensitive step, not the --jobs pool
  grep -qE 'bats tests/requirements/req-286\.bats tests/requirements/req-323\.bats tests/harness/port-conformance\.bats' "$BAR"
}

@test "AB#616: ci.yml mirrors the bar's merged pool (gate<->CI parity)" {
  local ci="${REPO}/.github/workflows/ci.yml"
  [ -f "$ci" ]
  # same serial-sensitive step (real-tree pair + port-conformance)
  grep -qE 'bats tests/requirements/req-286\.bats tests/requirements/req-323\.bats tests/harness/port-conformance\.bats' "$ci"
  # same single merged pool over requirements + harness minus the three serial files
  grep -qE "find tests/requirements tests/harness -name '\*\.bats'" "$ci"
  grep -qE "! -name 'port-conformance\.bats'" "$ci"
  # no standalone harness-only step left
  ! grep -qE '^\s*- name: BATS harness tests$' "$ci"
}

# AB#793 — the parity test above matches the serial line by PREFIX, so it cannot
# see either side add or drop a trailing serial file. These extractors read each
# side's serial step and pool `find` exclusions as SETS, with the bar as the
# source of truth, so ci.yml must match it exactly. AB#881 returned
# gate-hooks-req-710-timing.bats to the pool on both sides (its REQ-710 bounds
# are on CPU time now, which pool load does not change), so the parity check
# also pins that it is serial on NEITHER side: the two sides re-adding it
# together is red, not only one side alone.

# _bar_serial_files <bar> — the files the bar's serial-sensitive step runs.
_bar_serial_files() {
  awk '/_VBAR_TIMING_LABEL="serial-sensitive"/ { f = 1; next }
       f && /_vbar_step_bats/ { for (i = 1; i <= NF; i++) if ($i ~ /\.bats$/) print $i; exit }' "$1" | sort
}

# _bar_pool_excludes <bar> — what the bar's pool `find`s exclude, PER find:
# "<find root>/<name>" for each `! -name '<name>'` (the root is the find's first
# path; an exclusion outside a find prints "<no find>/<name>"), so a name moved
# from one find to the other no longer matches the serial set.
# DEFERRED: AB#962 — text parser: a comment naming "find …" or a find without -print0 on its line can misattribute the root; replace with one source for the serial list.
_bar_pool_excludes() {
  awk '/echo "### bats requirements \(rest\) \+ harness/ { f = 1; next }
       f && /_VBAR_TIMING_LABEL="pool"/ { exit }
       !f { next }
       match($0, /find [^ ]+/) { root = substr($0, RSTART + 5, RLENGTH - 5) }
       { s = $0
         while (match(s, /! -name '\''[^'\'']+'\''/)) {
           print (root == "" ? "<no find>" : root) "/" substr(s, RSTART + 9, RLENGTH - 10)
           s = substr(s, RSTART + RLENGTH)
         } }
       /-print0/ { root = "" }' "$1" | sort
}

# _ci_serial_files <ci.yml> — the files ci.yml's serial-sensitive step runs.
_ci_serial_files() {
  awk '/- name: BATS serial-sensitive/ { f = 1; next }
       f && /run:/ { for (i = 1; i <= NF; i++) if ($i ~ /\.bats$/) print $i; exit }' "$1" | sort
}

# _ci_pool_excludes <ci.yml> — the basenames ci.yml's pool `find` excludes.
_ci_pool_excludes() {
  awk '/- name: BATS requirements \+ harness \(single --jobs pool\)/ { f = 1; next }
       f && /^[[:space:]]*- name:/ { exit }
       f' "$1" | grep -oE "! -name '[^']+'" | sed "s/^! -name '//; s/'\$//" | sort
}

# _basenames — stdin paths -> sorted basenames.
_basenames() { sed 's|.*/||' | sort; }

# _serial_parity <bar> <ci.yml> — 0 iff each side's pool excludes exactly its
# serial files (the bar's per find, each serial file excluded by the find over
# its own directory; ci.yml's single find by basename), both sides run the SAME
# serial set, and that set does NOT hold the REQ-710 timing file (AB#881: it
# runs in the pool). Prints the offending sets on failure.
_serial_parity() {
  local bar="$1" ci="$2" bs cs bx cx
  bs="$(_bar_serial_files "$bar")"; cs="$(_ci_serial_files "$ci")"
  bx="$(_bar_pool_excludes "$bar")"; cx="$(_ci_pool_excludes "$ci")"
  printf 'bar serial:\n%s\nci serial:\n%s\nbar pool excludes:\n%s\nci pool excludes:\n%s\n' \
    "$bs" "$cs" "$bx" "$cx"
  [ -n "$bs" ] && [ -n "$bx" ] || { echo "FAIL: could not parse the bar"; return 1; }
  [ "$bx" = "$bs" ] \
    || { echo "FAIL: bar pool excludes (per find) != bar serial files"; return 1; }
  [ "$cs" = "$bs" ] || { echo "FAIL: ci.yml serial set != bar serial set"; return 1; }
  [ "$cx" = "$(_basenames <<<"$cs")" ] \
    || { echo "FAIL: ci.yml pool excludes != ci.yml serial files"; return 1; }
  # Both sides agree here, so the bar's set speaks for all four.
  if grep -qxF 'tests/harness/gate-hooks-req-710-timing.bats' <<<"$bs"; then
    echo "FAIL: the REQ-710 timing file is serial (out of the pool) on both sides; its bounds are on CPU time, so it runs in the pool (AB#881)"
    return 1
  fi
}

@test "AB#881: ci.yml runs the bar's exact serial set, excludes it from the pool, and pools the REQ-710 timing file" {
  run _serial_parity "$BAR" "${REPO}/.github/workflows/ci.yml"
  echo "$output"
  [ "$status" -eq 0 ]
  # the timing file exists where the harness pool `find` (both sides) picks it up
  [ "$(grep -c '^@test ' "${REPO}/tests/harness/gate-hooks-req-710-timing.bats")" -ge 1 ]
}

@test "AB#881: the serial-parity check has teeth (either side alone, or both together, making the REQ-710 timing file serial is red; so is the bar excluding a file from the wrong find)" {
  local ci="${REPO}/.github/workflows/ci.yml" t='tests/harness/gate-hooks-req-710-timing.bats'
  local serial_add pool_ci pool_bar
  # Mutate SCRATCH copies only; the tracked files are never edited.
  # Re-add the timing file to the end of a serial line (it ends in port-conformance).
  serial_add="s#\(tests/harness/port-conformance\.bats\)\$#\1 ${t}#"
  # Re-add its exclusion to a pool find (ci.yml's one, the bar's harness one).
  pool_ci="s#! -name 'port-conformance\.bats' | sort)#! -name 'port-conformance.bats' ! -name 'gate-hooks-req-710-timing.bats' | sort)#"
  pool_bar="s#! -name 'port-conformance\.bats' -print0#! -name 'port-conformance.bats' ! -name 'gate-hooks-req-710-timing.bats' -print0#"
  sed "$serial_add" "$ci" >"$TMP/ci-serial.yml"
  sed "$pool_ci" "$ci" >"$TMP/ci-pool.yml"
  sed -e "$serial_add" -e "$pool_ci" "$ci" >"$TMP/ci-both.yml"
  sed "$serial_add" "$BAR" >"$TMP/bar-serial.sh"
  sed "$pool_bar" "$BAR" >"$TMP/bar-pool.sh"
  sed -e "$serial_add" -e "$pool_bar" "$BAR" >"$TMP/bar-both.sh"
  # The port-conformance exclusion MOVED from the harness find to the
  # requirements find: that file then runs serially AND in the pool, while the
  # pooled set of excluded names is unchanged.
  sed -e "s#! -name 'port-conformance\.bats' -print0#-print0#" \
      -e "s#! -name 'req-323\.bats' -print0#! -name 'req-323.bats' ! -name 'port-conformance.bats' -print0#" \
      "$BAR" >"$TMP/bar-moved.sh"
  # each mutation changed exactly its one line (else the red below would be
  # vacuous, or red for another reason); `run` + status, because a bare `! cmd`
  # never fails a bats test
  local f
  for f in ci-serial.yml ci-pool.yml bar-serial.sh bar-pool.sh; do
    case "$f" in ci-*) run diff "$ci" "$TMP/$f" ;; *) run diff "$BAR" "$TMP/$f" ;; esac
    [ "$status" -eq 1 ] || { echo "mutation did not apply: $f"; return 1; }
    [ "$(grep -c '^[<>]' <<<"$output")" -eq 2 ] || { echo "mutation changed more than one line: $f"; return 1; }
  done
  [ "$(grep -cF "$t" "$TMP/ci-both.yml")" -gt "$(grep -cF "$t" "$ci")" ]
  [ "$(_bar_pool_excludes "$TMP/bar-moved.sh" | _basenames)" = "$(_bar_pool_excludes "$BAR" | _basenames)" ]
  grep -qF "! -name 'req-323.bats' ! -name 'port-conformance.bats' -print0" "$TMP/bar-moved.sh"
  [ "$(grep -cF "! -name 'port-conformance.bats'" "$TMP/bar-moved.sh")" -eq 1 ]
  run _serial_parity "$TMP/bar-moved.sh" "$ci"; [ "$status" -ne 0 ]
  [[ "$output" == *"bar pool excludes (per find)"* ]]
  # one side alone
  run _serial_parity "$BAR" "$TMP/ci-serial.yml"; [ "$status" -ne 0 ]
  [[ "$output" == *"ci.yml serial set != bar serial set"* ]]
  run _serial_parity "$BAR" "$TMP/ci-pool.yml"; [ "$status" -ne 0 ]
  [[ "$output" == *"ci.yml pool excludes"* ]]
  run _serial_parity "$TMP/bar-serial.sh" "$ci"; [ "$status" -ne 0 ]
  [[ "$output" == *"bar pool excludes (per find) != bar serial files"* ]]
  run _serial_parity "$TMP/bar-pool.sh" "$ci"; [ "$status" -ne 0 ]
  [[ "$output" == *"bar pool excludes (per find) != bar serial files"* ]]
  # both sides together, consistently: still red
  run _serial_parity "$TMP/bar-both.sh" "$TMP/ci-both.yml"; [ "$status" -ne 0 ]
  [[ "$output" == *"the REQ-710 timing file is serial (out of the pool) on both sides"* ]]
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
  _install_step "${REPO}/.github/workflows/ci.yml" quality >"$TMP/step.sh"
  cd "$TMP/wd"
  # GitHub runs a bare `run:` block with `bash -e`.
  run env PATH="$TMP/gitbin:$PATH" RUNNER_TEMP="$TMP/rt" GITHUB_PATH="$TMP/ghpath" \
    STUB_GIT_LOG="$TMP/git.log" STUB_BATS_VERSION="$1" STUB_SHA="$2" \
    bash -e "$TMP/step.sh"
  cd "$REPO"
}

_pin_sha() { sed -n 's/^BATS_PINNED_SHA="\(.*\)"/\1/p' "${REPO}/scripts/lint-shell.sh"; }

@test "AB#661: ci.yml and release.yml run the identical bats install step and it installs the pin" {
  ci_step="$(_install_step "${REPO}/.github/workflows/ci.yml" quality)"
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

# The serial-sensitive step's exact bats arguments with timing off.
_SERIAL_ARGS='tests/requirements/req-286.bats tests/requirements/req-323.bats tests/harness/port-conformance.bats'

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
  [ "$(sed -n 1p "$TMP/bats-runs.log")" = "$_SERIAL_ARGS" ]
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
  [ "$(sed -n 1p "$TMP/bats-runs.log")" = "$_SERIAL_ARGS" ]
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

# AB#881 — every gate-hooks file runs in the --jobs pool, which is sound only
# while none of them bounds the wall clock (the AB#785 flake). The cost bounds
# live in gate-hooks-helpers.bash's drivers, on CPU time (cpu_ms); the wall
# clock is read there only for the hang guard.
@test "AB#881: the pooled gate-hooks suites bound CPU time; the wall clock is only their hang guard" {
  local f n=0 hits h="${REPO}/tests/harness/gate-hooks-helpers.bash"
  # no gate-hooks file in either side's serial step
  [ -z "$(_bar_serial_files "$BAR" | grep 'gate-hooks' || true)" ]
  [ -z "$(_ci_serial_files "${REPO}/.github/workflows/ci.yml" | grep 'gate-hooks' || true)" ]
  # no gate-hooks .bats file reads the wall clock itself, or bounds the drivers'
  # elapsed time ($wall, $_el) by anything but the hang guard
  for f in "${REPO}"/tests/harness/gate-hooks*.bats; do
    n=$((n + 1))
    hits="$(grep -nE 'SECONDS|date \+%s' "$f" || true)"
    [ -z "$hits" ] || { echo "wall-clock read in ${f##*/}:"; echo "$hits"; return 1; }
    hits="$(grep -nE '\$\{?(wall|_el)\b.*-(lt|le|ge|gt|eq) ' "$f" | grep -v 'GATE_HOOKS_HANG_S' || true)"
    [ -z "$hits" ] || { echo "a wall-clock bound in ${f##*/}:"; echo "$hits"; return 1; }
  done
  [ "$n" -ge 2 ]
  # the helpers compare the wall clock only against the hang guard
  grep -qx 'GATE_HOOKS_HANG_S=120' "$h"
  hits="$(grep -nE 'SECONDS|date \+%s' "$h" | grep -E -- '-(lt|le|ge|gt|eq) ' | grep -v 'GATE_HOOKS_HANG_S' || true)"
  [ -z "$hits" ] || { echo "a wall-clock bound in gate-hooks-helpers.bash:"; echo "$hits"; return 1; }
  # and both cost drivers measure with cpu_ms
  grep -qF 'cpu_ms "$WORK/cpu-run.out" _cpu_status' "$h"
  grep -qF 'cpu_ms /dev/null _timed_hook_body' "$h"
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
