#!/usr/bin/env bats
# AB#523: gitleaks hardening — the AzDO/Figma PAT rule in .gitleaks.toml, and
# the local pre-commit hook (scripts/git-hooks/pre-commit) that runs it against
# staged changes before a commit ever leaves the machine.
#
# Two kinds of coverage, deliberately kept separate:
#   1. Tests that exercise the REAL .gitleaks.toml rule through the real
#      `gitleaks` binary — these are the only tests that can catch a regex or
#      allowlist typo, so they are not allowed to be stubbed away. They skip
#      (with a message, not silently) when gitleaks isn't installed, per house
#      bats convention — CI's "Secret scan" steps cover the real binary
#      separately and do not depend on these.
#   2. Tests that exercise the HOOK SCRIPT's own control flow (block on leak,
#      pass on clean, warn-and-pass when the scanner is missing) via a stub
#      `gitleaks` on PATH, so they run everywhere regardless of whether the
#      real binary is installed — including in this repo's own BATS step,
#      which in ci.yml runs BEFORE gitleaks is downloaded.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

# A syntactically-valid 52-char AzDO-PAT-shaped fixture. Not a real credential
# — generated for this test file.
FIXTURE_PAT="iK2ZWeqhFWCEPyYngFb51yBMWXaSCrUZoL8g5ubbbPIa84yRnBUb"

setup() {
  TMP="$(mktemp -d)"
  SCRATCH="$TMP/scratch-repo"
  mkdir -p "$SCRATCH/scripts/git-hooks"
  git init -q "$SCRATCH"
  git -C "$SCRATCH" config user.email 'bats@example.com'
  git -C "$SCRATCH" config user.name 'bats'
  cp "${REPO_ROOT}/scripts/git-hooks/pre-commit" "$SCRATCH/scripts/git-hooks/pre-commit"
  chmod +x "$SCRATCH/scripts/git-hooks/pre-commit"
  cp "${REPO_ROOT}/.gitleaks.toml" "$SCRATCH/.gitleaks.toml"
  git -C "$SCRATCH" config core.hooksPath scripts/git-hooks
  # This seed commit is itself scanned by the very hook under test (harmless —
  # none of these three seed files trip the rule — but expect its INFO/WARN
  # lines to show up if you run this file with -v; that is the hook working,
  # not a second, unrelated invocation).
  printf 'seed\n' >"$SCRATCH/README"
  git -C "$SCRATCH" add README .gitleaks.toml scripts/git-hooks/pre-commit
  git -C "$SCRATCH" commit -q -m 'seed'
}

teardown() {
  [ -n "${TMP:-}" ] && rm -rf "$TMP"
}

# --- 1. the real .gitleaks.toml rule ----------------------------------------

@test "AB#523: real .gitleaks.toml rule (gitleaks detect --no-git) catches an AzDO-PAT-shaped fixture" {
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally — install with 'brew install gitleaks' to exercise this locally; CI's Secret scan steps cover the real binary"
  fixture="$TMP/fixture-leak"
  mkdir -p "$fixture"
  printf 'AZURE_DEVOPS_PAT=%s\n' "$FIXTURE_PAT" >"$fixture/leak.env"
  # -v: the non-verbose summary never names the rule, only a leak count — the
  # RuleID is what proves THIS rule fired and not some unrelated default one.
  run gitleaks detect --no-git --source "$fixture" --config "${REPO_ROOT}/.gitleaks.toml" --no-banner -v
  [ "$status" -ne 0 ]
  [[ "$output" == *"azdo-figma-pat"* ]]
}

@test "AB#523: real .gitleaks.toml rule also fires for FIGMA_PAT" {
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally"
  fixture="$TMP/fixture-figma"
  mkdir -p "$fixture"
  printf 'FIGMA_PAT="%s"\n' "$FIXTURE_PAT" >"$fixture/leak.env"
  run gitleaks detect --no-git --source "$fixture" --config "${REPO_ROOT}/.gitleaks.toml" --no-banner -v
  [ "$status" -ne 0 ]
  [[ "$output" == *"azdo-figma-pat"* ]]
}

@test "AB#523: real .gitleaks.toml rule does not false-positive on the documented placeholder shape" {
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally"
  fixture="$TMP/fixture-clean"
  mkdir -p "$fixture"
  printf 'AZURE_DEVOPS_PAT="YOUR-PAT-TOKEN-HERE"\n' >"$fixture/clean.env"
  run gitleaks detect --no-git --source "$fixture" --config "${REPO_ROOT}/.gitleaks.toml" --no-banner
  [ "$status" -eq 0 ]
}

@test "AB#523: real .gitleaks.toml stays clean against this repo's own tree (history + working tree)" {
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally"
  run gitleaks detect --source "${REPO_ROOT}" --config "${REPO_ROOT}/.gitleaks.toml" --redact --no-banner
  [ "$status" -eq 0 ]
  run gitleaks detect --no-git --source "${REPO_ROOT}" --config "${REPO_ROOT}/.gitleaks.toml" --redact --no-banner
  [ "$status" -eq 0 ]
}

# --- 2. the hook script's own control flow (stubbed gitleaks) --------------

stub_gitleaks() {
  # $1 = exit code the stub should return
  mkdir -p "$TMP/stubbin"
  cat >"$TMP/stubbin/gitleaks" <<EOF
#!/usr/bin/env bash
echo "stub gitleaks invoked: \$*" >&2
exit $1
EOF
  chmod +x "$TMP/stubbin/gitleaks"
}

@test "pre-commit hook blocks the commit when gitleaks (stubbed) reports a leak" {
  stub_gitleaks 1
  printf 'AZURE_DEVOPS_PAT=%s\n' "$FIXTURE_PAT" >"$SCRATCH/leak.env"
  git -C "$SCRATCH" add leak.env
  run env PATH="$TMP/stubbin:$PATH" git -C "$SCRATCH" commit -m "should be blocked"
  [ "$status" -ne 0 ]
  [[ "$output" == *"COMMIT BLOCKED"* ]]

  # nothing new was committed (still just the seed commit from setup)
  run git -C "$SCRATCH" log --oneline
  [ "${#lines[@]}" -eq 1 ]
}

@test "pre-commit hook allows the commit when gitleaks (stubbed) reports clean" {
  stub_gitleaks 0
  printf 'benign\n' >"$SCRATCH/ok.txt"
  git -C "$SCRATCH" add ok.txt
  run env PATH="$TMP/stubbin:$PATH" git -C "$SCRATCH" commit -m "should pass"
  [ "$status" -eq 0 ]

  run git -C "$SCRATCH" log --oneline
  [ "${#lines[@]}" -eq 2 ]
}

@test "pre-commit hook warns loudly and still allows the commit when gitleaks is not installed" {
  # A restricted PATH standing in for "gitleaks was never installed on this
  # machine" — deliberately excludes every dir this session's real PATH may
  # have gitleaks on (e.g. Homebrew's), while keeping the basics `git` and
  # `git commit`'s hook invocation need (git itself, /usr/bin/env, sh/bash).
  printf 'benign\n' >"$SCRATCH/ok2.txt"
  git -C "$SCRATCH" add ok2.txt
  run env PATH="/usr/bin:/bin" git -C "$SCRATCH" commit -m "should pass with a warning"
  [ "$status" -eq 0 ]
  [[ "$output" == *"gitleaks is not on PATH"* ]]

  run git -C "$SCRATCH" log --oneline
  [ "${#lines[@]}" -eq 2 ]
}

@test "pre-commit hook fails open (with a warning) when .gitleaks.toml is missing" {
  rm -f "$SCRATCH/.gitleaks.toml"
  printf 'benign\n' >"$SCRATCH/ok3.txt"
  git -C "$SCRATCH" add ok3.txt
  run git -C "$SCRATCH" commit -m "should pass, config missing"
  [ "$status" -eq 0 ]
  [[ "$output" == *"SKIPPED"* ]]
}
