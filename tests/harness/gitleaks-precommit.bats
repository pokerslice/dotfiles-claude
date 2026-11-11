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

# Syntactically-valid, RANDOM-looking fixtures. Not real credentials.
#
# Random, not sequential/low-complexity (e.g. "abc...XYZ"): gitleaks has a
# built-in low-entropy/low-complexity suppression heuristic that silently
# drops sequential-alphabet-shaped strings even when a rule's regex matches —
# verified the hard way while building this file (a `figd_AbCdEfGh...` fixture
# vacuously passed the "no leak" assertion for the wrong reason: gitleaks
# never reported it at all, rule or no rule). Every fixture below was
# generated with Python's `random`, not typed by hand.
FIXTURE_PAT="iK2ZWeqhFWCEPyYngFb51yBMWXaSCrUZoL8g5ubbbPIa84yRnBUb"
FIXTURE_EXT_PAT="L2m69I7wDdQGnMo6sFSYnvCeqmkfCXIxmEYupOYzBneBDtnhP0NR"
FIXTURE_FORGE_PAT="vQ24rzYyoBezVQAa3DnIgwYbxTxaqK0jcBlreWjzRU0x5PKEkF24"
# figma-pat-native (below) has no FIGMA_PAT-adjacency requirement by design
# (AB#523 security review round 2: the figd_ prefix is self-identifying), so
# this literal value is itself a real match for that rule wherever it's
# committed — including right here. gitleaks:allow is gitleaks' own inline
# escape hatch for exactly this (verified it suppresses the finding); an
# anchored .gitleaks.toml allowlist entry would be the wrong tool since this
# is one specific string on one specific line, not a whole file.
FIXTURE_FIGD_PAT="figd_NxakieS4p6rwz5rktNRWihS7hyJPlJtG7A2oOFmJwbbY" # gitleaks:allow

setup() {
  TMP="$(mktemp -d "${TMPDIR:-/tmp}/gitleaks-precommit.XXXXXX")"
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

# security review B1: AZURE_DEVOPS_EXT_PAT (the CI-secret-variable identifier
# templates/board.env.example literally instructs `export AZURE_DEVOPS_EXT_PAT=<pat>`)
# tripped no rule before this fix.
@test "AB#523 (B1): real .gitleaks.toml rule fires for AZURE_DEVOPS_EXT_PAT" {
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally"
  fixture="$TMP/fixture-ext"
  mkdir -p "$fixture"
  printf 'export AZURE_DEVOPS_EXT_PAT=%s\n' "$FIXTURE_EXT_PAT" >"$fixture/leak.env"
  run gitleaks detect --no-git --source "$fixture" --config "${REPO_ROOT}/.gitleaks.toml" --no-banner -v
  [ "$status" -ne 0 ]
  [[ "$output" == *"azdo-figma-pat"* ]]
}

@test "AB#523 (B1): real .gitleaks.toml rule fires for FORGE_PAT" {
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally"
  fixture="$TMP/fixture-forge"
  mkdir -p "$fixture"
  printf 'FORGE_PAT=%s\n' "$FIXTURE_FORGE_PAT" >"$fixture/leak.env"
  run gitleaks detect --no-git --source "$fixture" --config "${REPO_ROOT}/.gitleaks.toml" --no-banner -v
  [ "$status" -ne 0 ]
  [[ "$output" == *"azdo-figma-pat"* ]]
}

# security review A1: a JSON-quoted key ({"AZURE_DEVOPS_PAT": "<pat>"}) never
# fired before this fix — the closing quote before the colon wasn't accounted
# for in the identifier arm.
@test "AB#523 (A1): real .gitleaks.toml rule fires for a JSON-quoted key" {
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally"
  fixture="$TMP/fixture-json"
  mkdir -p "$fixture"
  printf '{"AZURE_DEVOPS_PAT": "%s"}\n' "$FIXTURE_PAT" >"$fixture/leak.json"
  run gitleaks detect --no-git --source "$fixture" --config "${REPO_ROOT}/.gitleaks.toml" --no-banner -v
  [ "$status" -ne 0 ]
  [[ "$output" == *"azdo-figma-pat"* ]]
}

# security review B2: a REAL Figma token (figd_ + 40+ [A-Za-z0-9_-]) is a
# different shape from the generic 52-char-alnum rule above — the underscore
# breaks the alnum-only run, so azdo-figma-pat alone never catches it, and no
# default gitleaks rule backs it up either. figma-pat-native is the fix.
@test "AB#523 (B2): real .gitleaks.toml rule fires for a native figd_-shaped Figma token" {
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally"
  fixture="$TMP/fixture-figd"
  mkdir -p "$fixture"
  printf 'FIGMA_PAT=%s\n' "$FIXTURE_FIGD_PAT" >"$fixture/leak.env"
  run gitleaks detect --no-git --source "$fixture" --config "${REPO_ROOT}/.gitleaks.toml" --no-banner -v
  [ "$status" -ne 0 ]
  [[ "$output" == *"figma-pat-native"* ]]
}

# security review round 2: figma-pat-native was loosened to drop the
# FIGMA_PAT-adjacency requirement entirely — the figd_ prefix is
# self-identifying, so a bare token in a script/JSON/fetch() call with no
# identifier anywhere nearby is still the likeliest real-leak shape, and
# adjacency-only would have missed exactly that.
@test "AB#523 (round 2): real .gitleaks.toml rule fires for a bare figd_ token with NO FIGMA_PAT adjacency" {
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally"
  fixture="$TMP/fixture-figd-bare"
  mkdir -p "$fixture"
  printf 'const client = new FigmaAPI(fetch("https://api.figma.com/v1/me", {headers:{"X-Figma-Token": "%s"}}));\n' \
    "$FIXTURE_FIGD_PAT" >"$fixture/app.js"
  run gitleaks detect --no-git --source "$fixture" --config "${REPO_ROOT}/.gitleaks.toml" --no-banner -v
  [ "$status" -ne 0 ]
  [[ "$output" == *"figma-pat-native"* ]]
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
  # security review L4: `cd` + `--source .` (relative), NOT an absolute
  # --source path. An absolute path makes gitleaks report absolute file
  # paths, which the anchored allowlist (`^secrets\.env\.example$` etc.)
  # never matches — silently disabling it — and this run also then mirrors
  # ci.yml's own invocations exactly, rather than a similar-but-different one.
  # A populated real secrets.env would still legitimately fail this test if
  # one exists inside the repo tree (the still-symlinked legacy layout can put
  # one there); that is gitleaks doing its job, not a bug in this test.
  command -v gitleaks >/dev/null 2>&1 || skip "gitleaks not installed locally"
  cd "${REPO_ROOT}" || return 1
  run gitleaks detect --source . --config .gitleaks.toml --redact --no-banner
  [ "$status" -eq 0 ]
  run gitleaks detect --no-git --source . --config .gitleaks.toml --redact --no-banner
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

# @falsifies hook:git-pre-commit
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
