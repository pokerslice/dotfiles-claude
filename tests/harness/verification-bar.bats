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
  # every bar these tests start takes it HERE. An inherited VBAR_LOCK_HELD
  # (this suite running inside a bar, or a queue gate) would make the lock
  # tests vacuous, so it is cleared.
  export VBAR_LOCK_DIR="$TMP/host-bar.lock"
  unset VBAR_LOCK_HELD VBAR_LOCK_MAX_POLLS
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
# lock is setup's VBAR_LOCK_DIR (never the real /tmp/claude one). Every wait
# below is bounded and synchronised on files, never on wall-clock timing, and
# every process a test backgrounds is killed (with its process group) in
# teardown, even when an assertion fails first.
# ---------------------------------------------------------------------------

# _lock_bin — a dir with ONLY the pinned stub bats, prepended to the real PATH
# (the lock needs mkdir/mv/date/find/sleep). A suite run logs "<BAR_TAG> begin"
# and "<BAR_TAG> end" to $TMP/order.log and, while $TMP/hold-<BAR_TAG> exists,
# blocks (bounded, ~120s) so the test decides when the holding bar finishes.
# With LOCK_PROBE set it also logs that lock's owner line and VBAR_LOCK_HELD.
_lock_bin() {
  mkdir -p "$TMP/lockbin"
  cat >"$TMP/lockbin/bats" <<EOF
#!/usr/bin/env bash
if [ "\$1" = "--version" ]; then echo "Bats $(_pin)"; exit 0; fi
echo "\${BAR_TAG:-?} begin" >>"$TMP/order.log"
if [ -n "\${LOCK_PROBE:-}" ]; then
  { cat "\$LOCK_PROBE/owner" || echo "owner=absent"; } >>"$TMP/probe.log" 2>&1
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

# _ps_bin — a stub `ps` that reports one fixed start time for every pid, so the
# pid-reuse check is deterministic (and works where a sandbox denies real ps).
_PS_START="Sat_Nov_7_08:00:00_2026"
_ps_bin() {
  mkdir -p "$TMP/psbin"
  printf '#!/bin/sh\necho "Sat Nov  7 08:00:00 2026"\n' >"$TMP/psbin/ps"
  chmod +x "$TMP/psbin/ps"
  printf '%s' "$TMP/psbin"
}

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

# _dead_pid — the pid of a process that has exited and been reaped.
_dead_pid() {
  local p
  ( exit 0 ) &
  p=$!
  wait "$p" || true
  printf '%s' "$p"
}

# _old <path> — backdate <path>'s mtime far past the one-minute staleness rule.
_old() { touch -t 200001010000 "$1"; }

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

  # A holds the lock and has recorded who it is: pid, host, start, tree.
  owner="$(cat "$VBAR_LOCK_DIR/owner")"
  echo "owner=$owner"
  [[ "$owner" == "pid=$apid host=$HOSTNAME pstart="*" since="* ]]
  [[ "$owner" == *" path=$a" ]]

  # B's wait is bounded (~2 min) only so a release regression fails, not hangs.
  _bg "$TMP/b.out" env BAR_TAG=B VBAR_LOCK_MAX_POLLS=240 PATH="$bin:$PATH" bash "$BAR" run "$b"
  bpid="$BG_LAST"
  # B waits, and says on whom (A's pid and tree) and why it does not reclaim.
  _wait_for "$TMP/b.out" "held by: pid=$apid "
  grep -qF "path=$a" "$TMP/b.out"
  _wait_for "$TMP/b.out" "not reclaimed: holder pid $apid is running"
  # …and has not started a single suite while A holds the lock.
  [ -z "$(grep 'B begin' "$TMP/order.log" || true)" ]

  rm -f "$TMP/hold-A"
  arc=0; wait "$apid" || arc=$?
  brc=0; wait "$bpid" || brc=$?
  echo "A: rc=$arc"; cat "$TMP/a.out"; echo "B: rc=$brc"; cat "$TMP/b.out"; cat "$TMP/order.log"
  [ "$arc" -eq 0 ]
  [ "$brc" -eq 0 ]
  grep -qF "### BAR GREEN ###" "$TMP/b.out"
  grep -qF "acquired after waiting" "$TMP/b.out"
  # Strictly one after the other: both of A's steps, then both of B's.
  [ "$(tr '\n' ',' <"$TMP/order.log")" = "A begin,A end,A begin,A end,B begin,B end,B begin,B end," ]
  [ ! -e "$VBAR_LOCK_DIR" ]
}

@test "AB#883: a lock whose holder pid is dead is reclaimed and the bar runs" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  dead="$(_dead_pid)"
  mkdir -p "$VBAR_LOCK_DIR"
  printf 'pid=%s host=%s since=2026-01-01T00:00:00Z path=/gone/tree\n' "$dead" "$HOSTNAME" \
    >"$VBAR_LOCK_DIR/owner"
  VBAR_LOCK_MAX_POLLS=20 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"reclaimed the host bar lock"*"holder pid $dead has exited"*"pid=$dead "*"/gone/tree"* ]]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  [ ! -e "$VBAR_LOCK_DIR" ]
  [ ! -e "${VBAR_LOCK_DIR}.reclaim" ]
}

@test "AB#883: a dead holder recorded under another host name is still reclaimed (the host is not compared)" {
  # A /tmp lock is single-host; a renamed host (Kjells-MBP -> Kjells-MBP.local)
  # must not make a dead holder unjudgeable and wedge every later bar.
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  dead="$(_dead_pid)"
  mkdir -p "$VBAR_LOCK_DIR"
  printf 'pid=%s host=renamed-host.local pstart=? since=2026-01-01T00:00:00Z path=/renamed\n' "$dead" \
    >"$VBAR_LOCK_DIR/owner"
  VBAR_LOCK_MAX_POLLS=20 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"reclaimed the host bar lock"*"host=renamed-host.local"* ]]
  [ ! -e "$VBAR_LOCK_DIR" ]
}

@test "AB#883: a live holder is never reclaimed, and the wait says why" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  : >"$TMP/order.log"
  mkdir -p "$VBAR_LOCK_DIR"
  live="pid=$$ host=$HOSTNAME pstart=? since=2026-01-01T00:00:00Z path=/live/tree"
  printf '%s\n' "$live" >"$VBAR_LOCK_DIR/owner"
  VBAR_LOCK_MAX_POLLS=2 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 75 ]
  [[ "$output" == *"held by: $live"* ]]
  [[ "$output" == *"not reclaimed: holder pid $$ is running"* ]]
  [[ "$output" == *"nothing was tested"* ]]
  [ "$(cat "$VBAR_LOCK_DIR/owner")" = "$live" ]
  [ ! -s "$TMP/order.log" ]
}

@test "AB#883: a FRESH reclaim mutex is respected; the wait names it and how to clear it" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  : >"$TMP/order.log"
  dead="$(_dead_pid)"
  mkdir -p "$VBAR_LOCK_DIR"
  stale="pid=$dead host=$HOSTNAME pstart=? since=2026-01-01T00:00:00Z path=/stale/tree"
  printf '%s\n' "$stale" >"$VBAR_LOCK_DIR/owner"
  # Another waiter is mid-reclaim right now: this one must not reclaim too.
  mkdir "${VBAR_LOCK_DIR}.reclaim"
  VBAR_LOCK_MAX_POLLS=2 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 75 ]
  [[ "$output" == *"not reclaimed: another waiter is reclaiming it"* ]]
  [[ "$output" == *"reclaim mutex present: ${VBAR_LOCK_DIR}.reclaim"* ]]
  [[ "$output" == *"rm -rf '${VBAR_LOCK_DIR}' '${VBAR_LOCK_DIR}.reclaim'"* ]]
  [ "$(cat "$VBAR_LOCK_DIR/owner")" = "$stale" ]
  [ -d "${VBAR_LOCK_DIR}.reclaim" ]
  [ ! -s "$TMP/order.log" ]
}

@test "AB#883: an ORPHANED (over a minute old) reclaim mutex is removed and the dead holder reclaimed" {
  # A reclaimer killed between its mkdir and rmdir must not wedge reclaim forever.
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  dead="$(_dead_pid)"
  mkdir -p "$VBAR_LOCK_DIR"
  printf 'pid=%s host=%s pstart=? since=2026-01-01T00:00:00Z path=/stale/tree\n' "$dead" "$HOSTNAME" \
    >"$VBAR_LOCK_DIR/owner"
  mkdir "${VBAR_LOCK_DIR}.reclaim"
  _old "${VBAR_LOCK_DIR}.reclaim"
  VBAR_LOCK_MAX_POLLS=20 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"removed a stale reclaim mutex"* ]]
  [[ "$output" == *"reclaimed the host bar lock"*"pid=$dead "* ]]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  [ ! -e "$VBAR_LOCK_DIR" ]
  [ ! -e "${VBAR_LOCK_DIR}.reclaim" ]
}

@test "AB#883: an owner-less lock is waited on while fresh and reclaimed once over a minute old" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  mkdir -p "$VBAR_LOCK_DIR"
  # Fresh: its acquirer may be between mkdir and writing the record.
  VBAR_LOCK_MAX_POLLS=2 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "fresh: status=$status output=$output"
  [ "$status" -eq 75 ]
  [[ "$output" == *"not reclaimed: no owner record yet"* ]]
  [ -d "$VBAR_LOCK_DIR" ]
  # Over a minute old: its acquirer died before writing one.
  _old "$VBAR_LOCK_DIR"
  VBAR_LOCK_MAX_POLLS=20 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "aged: status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"reclaimed the host bar lock"*"no owner record for over a minute"* ]]
  [ ! -e "$VBAR_LOCK_DIR" ]
}

@test "AB#883: an EPERM holder (pid 1) is not judged unless its recorded start time disproves it" {
  # Decision: a pid this user cannot signal may be alive, so it is waited on, and
  # the wait says so. Only a recorded start time that differs from the live
  # pid's proves the holder gone (the pid was reused).
  bin="$(_lock_bin)"
  psbin="$(_ps_bin)"
  repo="$(_lock_repo repo-a)"
  mkdir -p "$VBAR_LOCK_DIR"
  rec="pid=1 host=$HOSTNAME pstart=? since=2026-01-01T00:00:00Z path=/pid-one"
  printf '%s\n' "$rec" >"$VBAR_LOCK_DIR/owner"
  VBAR_LOCK_MAX_POLLS=2 run env PATH="$psbin:$bin:$PATH" bash "$BAR" run "$repo"
  echo "no start time: status=$status output=$output"
  [ "$status" -eq 75 ]
  if kill -0 1 2>/dev/null; then
    [[ "$output" == *"not reclaimed: holder pid 1 is running"* ]]          # running as root
  else
    [[ "$output" == *"not reclaimed: holder pid 1 exists but cannot be signalled from here (EPERM"* ]]
  fi
  [ "$(cat "$VBAR_LOCK_DIR/owner")" = "$rec" ]

  printf 'pid=1 host=%s pstart=Thu_Jan_1_00:00:00_1970 since=2026-01-01T00:00:00Z path=/pid-one\n' "$HOSTNAME" \
    >"$VBAR_LOCK_DIR/owner"
  VBAR_LOCK_MAX_POLLS=20 run env PATH="$psbin:$bin:$PATH" bash "$BAR" run "$repo"
  echo "start time differs: status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"reclaimed the host bar lock"*"pid 1 is now a different process (started ${_PS_START}"* ]]
  [ ! -e "$VBAR_LOCK_DIR" ]
}

@test "AB#883: a reused pid (alive, but started after the holder) is reclaimed; the same start time is not" {
  bin="$(_lock_bin)"
  psbin="$(_ps_bin)"
  repo="$(_lock_repo repo-a)"
  mkdir -p "$VBAR_LOCK_DIR"
  same="pid=$$ host=$HOSTNAME pstart=${_PS_START} since=2026-01-01T00:00:00Z path=/same"
  printf '%s\n' "$same" >"$VBAR_LOCK_DIR/owner"
  VBAR_LOCK_MAX_POLLS=2 run env PATH="$psbin:$bin:$PATH" bash "$BAR" run "$repo"
  echo "same start: status=$status output=$output"
  [ "$status" -eq 75 ]
  [[ "$output" == *"not reclaimed: holder pid $$ is running"* ]]
  [ "$(cat "$VBAR_LOCK_DIR/owner")" = "$same" ]

  printf 'pid=%s host=%s pstart=Thu_Jan_1_00:00:00_1970 since=2026-01-01T00:00:00Z path=/reused\n' "$$" "$HOSTNAME" \
    >"$VBAR_LOCK_DIR/owner"
  VBAR_LOCK_MAX_POLLS=20 run env PATH="$psbin:$bin:$PATH" bash "$BAR" run "$repo"
  echo "reused: status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"pid $$ is now a different process"* ]]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  [ ! -e "$VBAR_LOCK_DIR" ]
}

@test "AB#883: a directory that is not a lock is never deleted; the bar runs UNSERIALIZED" {
  # VBAR_LOCK_DIR pointed at a real directory (say ~/.claude): owner-less and
  # old, so it looks reclaimable -- but reclaim removes only a lock's own names.
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  mkdir -p "$VBAR_LOCK_DIR/sub"
  echo keep >"$VBAR_LOCK_DIR/data.txt"
  _old "$VBAR_LOCK_DIR"
  VBAR_LOCK_MAX_POLLS=20 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"holds files that are not a lock's own"*"running UNSERIALIZED"* ]]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  [ "$(cat "$VBAR_LOCK_DIR/data.txt")" = "keep" ]
  [ -d "$VBAR_LOCK_DIR/sub" ]
}

@test "AB#883: a symlink at the lock path is never followed, judged or removed" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  dead="$(_dead_pid)"
  mkdir -p "$TMP/target"
  printf 'pid=%s host=%s pstart=? since=x path=/t\n' "$dead" "$HOSTNAME" >"$TMP/target/owner"
  _old "$TMP/target"
  ln -s "$TMP/target" "$TMP/link.lock"
  VBAR_LOCK_DIR="$TMP/link.lock" VBAR_LOCK_MAX_POLLS=20 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"is a symlink, not a lock this user created"*"running UNSERIALIZED"* ]]
  [ -L "$TMP/link.lock" ]
  [ -f "$TMP/target/owner" ]
}

@test "AB#883: a bar whose lock was replaced mid-run by another holder exits WITHOUT removing it" {
  # The release ownership check: the bar must remove only the record it wrote.
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  other="pid=$$ host=$HOSTNAME pstart=? since=2026-01-01T00:00:00Z path=/another/bar"
  printf '#!/usr/bin/env bash\nprintf "%%s\\n" "%s" >"%s/owner"\n' "$other" "$VBAR_LOCK_DIR" \
    >"$repo/scripts/lint-shell.sh"
  run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"is no longer this bar's"*"left alone"* ]]
  [ -d "$VBAR_LOCK_DIR" ]
  [ "$(cat "$VBAR_LOCK_DIR/owner")" = "$other" ]
}

@test "AB#883: an uncreatable lock fails OPEN -- the bar warns and runs UNSERIALIZED" {
  _skip_if_root
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  mkdir -p "$TMP/ro"
  chmod 555 "$TMP/ro"
  VBAR_LOCK_DIR="$TMP/ro/bar.lock" LOCK_PROBE="$TMP/ro/bar.lock" \
    run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  chmod 755 "$TMP/ro"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 0 ]
  [[ "$output" == *"cannot create the host bar lock $TMP/ro/bar.lock"*"running UNSERIALIZED"* ]]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  # Descendants are still told not to wait (nothing to wait on).
  grep -qx "held=1" "$TMP/probe.log"
  [ ! -e "$TMP/ro/bar.lock" ]
}

@test "AB#883: a failed owner write fails OPEN and leaves no lock behind" {
  _skip_if_root
  # umask 0277: the lock dir is created without write permission, so the owner
  # record cannot be written into it.
  run bash -c '
    source "$1" >/dev/null 2>&1
    umask 0277
    rc=0; _vbar_lock_acquire "t" 2 || rc=$?
    umask 022
    echo "rc=$rc held=${VBAR_LOCK_HELD:-unset} owned=${_VBAR_LOCK_OWNED:-none}"
  ' _ "$BAR"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"could not record an owner in $VBAR_LOCK_DIR"*"running UNSERIALIZED"* ]]
  [[ "$output" == *"rc=0 held=1 owned=none"* ]]
  [ ! -e "$VBAR_LOCK_DIR" ]
}

@test "AB#883: the default lock is /tmp/claude/verification-bar.lock, and an unsafe /tmp/claude fails OPEN untouched" {
  run bash -c 'source "$1" >/dev/null 2>&1; unset VBAR_LOCK_DIR; _vbar_lock_path' _ "$BAR"
  [ "$status" -eq 0 ]
  [ "$output" = "/tmp/claude/verification-bar.lock" ]

  # The default root is redirected (an internal, not an env knob) so the real
  # /tmp/claude is never touched. Each case: acquire, report, release.
  _root_case() {
    run bash -c '
      source "$1" >/dev/null 2>&1
      unset VBAR_LOCK_DIR
      _VBAR_LOCK_ROOT="$2"
      rc=0; _vbar_lock_acquire "t" 2 || rc=$?
      echo "rc=$rc held=${VBAR_LOCK_HELD:-unset} owned=${_VBAR_LOCK_OWNED:-none}"
      [ -n "${_VBAR_LOCK_OWNED:-}" ] && cat "$_VBAR_LOCK_OWNED/owner"
      _vbar_lock_cleanup
    ' _ "$BAR" "$1"
    echo "$1: $output"
  }

  # Absent: created 0700, the lock taken inside it and released.
  _root_case "$TMP/fresh-root"
  [ "$status" -eq 0 ]
  [[ "$output" == *"rc=0 held=1 owned=$TMP/fresh-root/verification-bar.lock"* ]]
  [[ "$output" == *"pid="*" path=t"* ]]
  [ -d "$TMP/fresh-root" ]
  [[ "$(ls -ld "$TMP/fresh-root")" == drwx------* ]]
  [ ! -e "$TMP/fresh-root/verification-bar.lock" ]

  # A symlink: never followed.
  mkdir -p "$TMP/elsewhere"
  ln -s "$TMP/elsewhere" "$TMP/link-root"
  _root_case "$TMP/link-root"
  [ "$status" -eq 0 ]
  [[ "$output" == *"$TMP/link-root is a symlink; running UNSERIALIZED"* ]]
  [[ "$output" == *"rc=0 held=1 owned=none"* ]]
  [ -z "$(ls -A "$TMP/elsewhere")" ]

  # Not a directory.
  echo x >"$TMP/file-root"
  _root_case "$TMP/file-root"
  [ "$status" -eq 0 ]
  [[ "$output" == *"is not a directory and cannot be created; running UNSERIALIZED"* ]]
  [ "$(cat "$TMP/file-root")" = "x" ]

  # Owned by another user (root's /): never used. Not runnable as root, where /
  # IS this user's and the lock would really be made there.
  if [ "$(id -u)" -ne 0 ]; then
    _root_case "/"
    [ "$status" -eq 0 ]
    [[ "$output" == *"/ is owned by another user; running UNSERIALIZED"* ]]
    [[ "$output" == *"rc=0 held=1 owned=none"* ]]
    [ ! -e "/verification-bar.lock" ]
  fi
}

@test "AB#883: a relative VBAR_LOCK_DIR is the one beside where the bar STARTED, not inside the tree" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  mkdir -p "$TMP/start"
  run bash -c 'cd "$1" && shift && exec env "$@"' _ "$TMP/start" \
    VBAR_LOCK_DIR=rel.lock LOCK_PROBE="$TMP/start/rel.lock" PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 0 ]
  grep -qE "^pid=[0-9]+ host=.* path=${repo}\$" "$TMP/probe.log"
  [ ! -e "$repo/rel.lock" ]
  [ ! -e "$TMP/start/rel.lock" ]
}

@test "AB#883: the lock is held while the bar runs and released when the bar fails" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  # The lint step (the bar's first) records the owner it sees, then FAILS.
  printf '#!/usr/bin/env bash\ncat "%s/owner" >>"%s/probe.log"\nexit 1\n' "$VBAR_LOCK_DIR" "$TMP" \
    >"$repo/scripts/lint-shell.sh"
  run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 1 ]
  grep -qF " path=$repo" "$TMP/probe.log"
  [ ! -e "$VBAR_LOCK_DIR" ]
}

# The bar installs ONLY an EXIT trap: bash runs it when TERM or INT ends the
# shell, so these two prove the EXIT trap (remove it and both fail) and that no
# INT/TERM handler is needed.
@test "AB#883: the lock is released when the running bar is TERMinated (exit 143)" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  : >"$TMP/order.log"
  : >"$TMP/hold-A"
  _bg "$TMP/a.out" env BAR_TAG=A PATH="$bin:$PATH" bash "$BAR" run "$repo"
  apid="$BG_LAST"
  _wait_for "$TMP/order.log" "A begin"
  [ -d "$VBAR_LOCK_DIR" ]
  kill -TERM "$apid"
  # bash acts on the signal once the foreground step returns.
  rm -f "$TMP/hold-A"
  rc=0; wait "$apid" || rc=$?
  echo "rc=$rc"; cat "$TMP/a.out"
  [ "$rc" -eq 143 ]
  [ ! -e "$VBAR_LOCK_DIR" ]
}

@test "AB#883: the lock is released when the running bar is INTerrupted like a Ctrl-C (exit 130)" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  : >"$TMP/order.log"
  : >"$TMP/hold-A"
  _bg "$TMP/a.out" env BAR_TAG=A PATH="$bin:$PATH" bash "$BAR" run "$repo"
  apid="$BG_LAST"
  _wait_for "$TMP/order.log" "A begin"
  [ -d "$VBAR_LOCK_DIR" ]
  # Ctrl-C signals the whole foreground process group: the bar and its suite.
  kill -INT -- "-$apid"
  rc=0; wait "$apid" || rc=$?
  echo "rc=$rc"; cat "$TMP/a.out"
  [ "$rc" -eq 130 ]
  [ ! -e "$VBAR_LOCK_DIR" ]
  [ -z "$(grep -F 'A end' "$TMP/order.log" || true)" ]
}

@test "AB#883: a bar interrupted while WAITING leaves the holder's lock alone" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  mkdir -p "$VBAR_LOCK_DIR"
  live="pid=$$ host=$HOSTNAME pstart=? since=2026-01-01T00:00:00Z path=/live/tree"
  printf '%s\n' "$live" >"$VBAR_LOCK_DIR/owner"
  _bg "$TMP/w.out" env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  wpid="$BG_LAST"
  _wait_for "$TMP/w.out" "held by: $live"
  kill -TERM "$wpid"
  rc=0; wait "$wpid" || rc=$?
  echo "rc=$rc"; cat "$TMP/w.out"
  [ "$rc" -eq 143 ]
  [ "$(cat "$VBAR_LOCK_DIR/owner")" = "$live" ]
  [ ! -e "${VBAR_LOCK_DIR}.reclaim" ]
}

@test "AB#883: cleanup removes a reclaim mutex this process holds" {
  run bash -c '
    source "$1" >/dev/null 2>&1
    mkdir "$VBAR_LOCK_DIR.reclaim"
    _VBAR_RECLAIM_OWNED="$VBAR_LOCK_DIR.reclaim"
    _vbar_cleanup
    [ -e "$VBAR_LOCK_DIR.reclaim" ] && echo LEFT || echo GONE
  ' _ "$BAR"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "GONE" ]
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
  [ ! -e "$VBAR_LOCK_DIR" ]
}

@test "AB#883: a caller that holds the lock (VBAR_LOCK_HELD=1) is not made to wait on it" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  mkdir -p "$VBAR_LOCK_DIR"
  live="pid=$$ host=$HOSTNAME pstart=? since=2026-01-01T00:00:00Z path=/the/queue"
  printf '%s\n' "$live" >"$VBAR_LOCK_DIR/owner"
  VBAR_LOCK_HELD=1 VBAR_LOCK_MAX_POLLS=2 run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"already held by the caller"* ]]
  [[ "$output" == *"### BAR GREEN ###"* ]]
  # The caller's lock is the caller's to release.
  [ "$(cat "$VBAR_LOCK_DIR/owner")" = "$live" ]
}

@test "AB#883: the bar's suites inherit VBAR_LOCK_HELD, so a bar or queue inside them never waits" {
  bin="$(_lock_bin)"
  repo="$(_lock_repo repo-a)"
  LOCK_PROBE="$VBAR_LOCK_DIR" run env PATH="$bin:$PATH" bash "$BAR" run "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 0 ]
  # Held during the suites, by this bar, for this tree…
  grep -qE "^pid=[0-9]+ host=.* pstart=.* path=${repo}\$" "$TMP/probe.log"
  # …and what runs INSIDE the suites is told so.
  grep -qx "held=1" "$TMP/probe.log"
  [ ! -e "$VBAR_LOCK_DIR" ]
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
  LOCK_PROBE="$VBAR_LOCK_DIR" run env PATH="$bin:$PATH" bash "$BAR" run-clean "$repo"
  echo "status=$status output=$output"; cat "$TMP/probe.log"
  [ "$status" -eq 0 ]
  grep -qF " path=${repo} (clean clone)" "$TMP/probe.log"
  [ ! -e "$VBAR_LOCK_DIR" ]
}
