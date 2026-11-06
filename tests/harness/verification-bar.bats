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
