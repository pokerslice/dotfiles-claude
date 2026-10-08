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
}

teardown() {
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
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

@test "AB#594: run-clean fails closed on a path that is not a git worktree (exit 65)" {
  mkdir -p "$TMP/notrepo"
  run bash "$BAR" run-clean "$TMP/notrepo"
  echo "status=$status output=$output"
  [ "$status" -eq 65 ]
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
  run env -i PATH="$bin" bash "$BAR" run "$repo"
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
  run env -i PATH="$bin" bash "$BAR" run "$repo"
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
  run env -i PATH="$bin" bash "$BAR" run "$repo"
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
  run env -i PATH="$bin" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"step failed (exit 65)"* ]]
}

@test "AB#661: CI and the bar resolve the identical bats pin from lint-shell.sh" {
  local ci="${REPO}/.github/workflows/ci.yml"
  pin="$(_pin)"
  [ -n "$pin" ]
  # The SAME sed expression appears verbatim in CI and in the bar…
  grep -qF "sed -n '${_PIN_SED}' scripts/lint-shell.sh" "$ci"
  grep -qF "sed -n '${_PIN_SED}'" "$BAR"
  # …the bar resolves exactly that value (its own resolver, sourced)…
  [ "$(bash -c "source '$BAR'; _vbar_pinned_bats")" = "$pin" ]
  # …and CI clones the tag built from it, never a second literal.
  grep -qF -- '--branch "v${batsv}"' "$ci"
  ! grep -qE -- '--branch v[0-9]' "$ci"
}

@test "AB#661: a lint-shell step exiting 65 is a failed change (exit 1)" {
  bin="$(_bar_bin)"
  _stub_bats "$(_pin)"
  repo="$(_fake_repo)"
  printf '#!/usr/bin/env bash\nexit 65\n' >"$repo/scripts/lint-shell.sh"
  run env -i PATH="$bin" bash "$BAR" run "$repo"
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
  run env -i PATH="$bin" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"step failed (exit 65)"* ]]
}

@test "AB#661: a gated tree declaring a different pin cannot make a wrong bats acceptable" {
  bin="$(_bar_bin)"
  _stub_bats "0.0.1-wrong"
  repo="$(_fake_repo)"
  printf '#!/usr/bin/env bash\nBATS_PINNED="0.0.1-wrong"\nexit 0\n' >"$repo/scripts/lint-shell.sh"
  run env -i PATH="$bin" bash "$BAR" run "$repo"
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
  run env -i PATH="$bin" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"### BAR GREEN ###"* ]]
}

@test "AB#661: CI fails the install step when the cloned bats is not the pin" {
  local ci="${REPO}/.github/workflows/ci.yml"
  # The version read back from the clone is compared to the pin read by the same
  # sed, and a mismatch exits non-zero (fails the job).
  grep -qF 'have="$(/tmp/bats/bin/bats --version)"' "$ci"
  grep -F 'test "$have" = "Bats ${batsv}"' "$ci" | grep -qF 'exit 1'
  # The check comes after the clone, not before it.
  [ "$(grep -nF 'git clone' "$ci" | head -n1 | cut -d: -f1)" -lt "$(grep -nF 'test "$have"' "$ci" | head -n1 | cut -d: -f1)" ]
}
