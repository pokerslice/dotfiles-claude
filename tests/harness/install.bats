#!/usr/bin/env bats
# Smoke coverage for scripts/install.sh — the minimum that must hold for the
# source/runtime split to be usable. Full coverage (de-symlink migration
# fixtures, --check failure modes, settings backup) is authored separately.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
load '../lib/fixture-repo'

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/install-bats-fake-home.XXXXXX")"
  export HOME="$FAKE_HOME"
  fixture_installer_env
  setup_ws
}
# (the per-test WS clone is made after make_scratch_repo is defined, below)

teardown() {
  [ -n "${FAKE_HOME:-}" ] && fixture_rm_rf "$FAKE_HOME"
  # AB#523's git-hooks tests use this — cleaned up here (not just at the end
  # of each test body) so a failed assertion mid-test can never abort before
  # cleanup runs and leave scratch state behind. Unset/empty in every other
  # test in this file, so this is a no-op for them.
  [ -n "${SCRATCH_PARENT:-}" ] && rm -rf "$SCRATCH_PARENT"
  true
}

# AB#523: a throwaway clone of this repo, exactly like req-474/req-475's
# pattern — install.sh's git-hooks step runs `git config --local
# core.hooksPath` against $REPO_DIR, so exercising it against the real
# checkout (as an earlier version of these tests did) mutates the developer's
# own .git/config as a side effect of running the test suite. A clone gives
# install.sh a real (but disposable) git repo to configure instead. Working
# tree files under active development are overlaid on top of the clone's
# committed state, same rationale as req-474.bats: a fix-in-progress must
# read as green, and a working-tree regression must read as red.
# AB#540: the clone+overlay is identical for every caller of this (same
# commit, same install.sh/pre-commit/.gitleaks.toml overlay), so it is built
# ONCE in setup_file (below, alongside the hooksPath snapshot) and each call
# here is just a cheap copy of that template — see tests/lib/fixture-repo.bash.
# AB#540/L1: fresh child name under a just-created mktemp dir, not
# `mktemp -d` + `rmdir` — the latter has a TOCTOU window between removing the
# directory and fixture_repo_copy recreating it.
make_scratch_repo() {
  # AB#1037: setup() already made it (WS); a test's own call reuses it.
  [ -z "${SCRATCH_REPO:-}" ] || return 0
  SCRATCH_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/install-bats-scratch-parent.XXXXXX")"; SCRATCH_PARENT="$(cd -P "$SCRATCH_PARENT" && pwd)"
  SCRATCH_REPO="$SCRATCH_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$SCRATCH_REPO"
  # AB#1037: a release is verified against origin, so the clone gets a bare one
  # holding the fixture's tag.
  fixture_bare_clone "${BATS_FILE_TMPDIR}/template" "$SCRATCH_PARENT/origin.git" fx_git
  fx_git -C "$SCRATCH_REPO" remote set-url origin "$SCRATCH_PARENT/origin.git"
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$SCRATCH_PARENT/origin.git"
}

# AB#1037: the harness in effect is a published RELEASE (REQ-1029), so every
# install here is `install.sh --release $REL`, run from a throwaway clone (WS,
# or a test's own scratch clone), never from the live checkout: a plain run
# only repairs the release in effect, and the clone-specific checks (runtime
# leftovers, core.hooksPath) are `--check-workspace`.
REL=v9.9.9
fx_git() {
  git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c tag.gpgsign=false \
      -c user.name=fixture -c user.email=fixture@example.invalid "$@"
}

# ── AB#523 round 3: the core.hooksPath snapshot/restore pair ────────────────
# Two helpers, both taking the repo AND the snapshot file as explicit
# arguments, that capture a clone's local core.hooksPath and put it back. They
# once wrapped this whole FILE (setup_file/teardown_file) around the real
# checkout, because pre-existing tests ran install.sh's main() against it.
# No test does any more — every install here runs from a throwaway clone with
# its own origin (AB#1037) — so that file-level write to the real checkout's
# .git/config is gone (SR-12); the round-trip tests below still prove the pair
# against scratch clones.
hookspath_snapshot_capture() {
  local root="$1" file="$2" val
  if val="$(git -C "$root" config --local --get core.hooksPath 2>/dev/null)"; then
    printf 'set\n%s\n' "$val" >"$file"
  else
    printf 'unset\n' >"$file"
  fi
}

hookspath_snapshot_restore() {
  local root="$1" file="$2" state val
  [ -f "$file" ] || return 0
  state="$(sed -n '1p' "$file")"
  if [ "$state" = "set" ]; then
    val="$(sed -n '2p' "$file")"
    git -C "$root" config --local core.hooksPath "$val"
  else
    git -C "$root" config --local --unset core.hooksPath 2>/dev/null || true
  fi
  rm -f "$file"
}

setup_file() {
  # AB#540/M3: kept serial within the file (belt-and-braces with the CLI's
  # --no-parallelize-within-files, see ci.yml). Nothing here writes the real
  # checkout any more; the guard stays because some tests share the per-file
  # template and redefine functions in-process.
  export BATS_NO_PARALLELIZE_WITHIN_FILE=1
  fixture_repo_build_template "$REPO_ROOT" "${BATS_FILE_TMPDIR}/template" \
    "scripts/install.sh" "home/hooks/lib.sh" "scripts/git-hooks/pre-commit" ".gitleaks.toml"
  chmod +x "${BATS_FILE_TMPDIR}/template/scripts/git-hooks/pre-commit"
  fx_git -C "${BATS_FILE_TMPDIR}/template" checkout -q -B main
  fx_git -C "${BATS_FILE_TMPDIR}/template" add -A
  fx_git -C "${BATS_FILE_TMPDIR}/template" commit -q --allow-empty -m "fixture release"
  fx_git -C "${BATS_FILE_TMPDIR}/template" tag "$REL"
}

# Every test gets the clone WS up front (an installer to run); a test that
# builds its own scratch repo reuses the same one.
setup_ws() { make_scratch_repo; WS="$SCRATCH_REPO"; }

@test "install.sh --dry-run changes nothing" {
  # with no store yet it reports what the rollout would do, and says what it
  # did not judge (AB#1056)
  rm -rf "$CLAUDE_HARNESS_STORE"
  run bash "$WS/scripts/install.sh" --dry-run --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  # (the store is named with repeated slashes collapsed: match its last part)
  [[ "$output" == *"note: no release store exists yet ("*"/.claude-harness), so this dry run did not ask origin"* ]]
  [[ "$output" == *"  →   create the release store "*"/.claude-harness"* ]]
  [ ! -e "$CLAUDE_HARNESS_STORE" ]
  [ ! -e "$FAKE_HOME/.claude" ]
  # with one (its origin pinned, no release in effect) it runs, and makes nothing
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$SCRATCH_PARENT/origin.git"
  run bash "$WS/scripts/install.sh" --dry-run --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_HOME/.claude" ]
  [ "$(ls -A "$CLAUDE_HARNESS_STORE")" = origin ]
}

@test "install.sh projects home/ into a real ~/.claude directory" {
  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  [ -d "$FAKE_HOME/.claude" ]
  [ ! -L "$FAKE_HOME/.claude" ]
  [ -L "$FAKE_HOME/.claude/agents" ]
  [ -L "$FAKE_HOME/.claude/CLAUDE.md" ]
  [ -L "$FAKE_HOME/.claude/boards" ]
  # AB#502: the orchestrator agent retired (the /drain skill owns the drain loop)
  # and the roster flattened — no orchestration/ or quality/ subdirs, the four
  # builders merged into implementer, pr-reviewer renamed to reviewer. Assert the
  # new flat roster resolves through the symlink and the retired subdir is gone.
  [ -f "$FAKE_HOME/.claude/agents/implementer.md" ]
  [ -f "$FAKE_HOME/.claude/agents/reviewer.md" ]
  [ -f "$FAKE_HOME/.claude/agents/debugger.md" ]
  [ -f "$FAKE_HOME/.claude/agents/test-writer.md" ]
  [ -f "$FAKE_HOME/.claude/agents/security-reviewer.md" ]
  [ ! -e "$FAKE_HOME/.claude/agents/orchestration/orchestrator.md" ]
}

@test "install.sh generates settings.json from base plus machine overlay" {
  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  settings="$FAKE_HOME/.claude/settings.json"
  [ -f "$settings" ]
  [ ! -L "$settings" ]
  run jq -e '.["_generated"]' "$settings"
  [ "$status" -eq 0 ]

  # machine-local key comes from the overlay…
  run jq -e '.model' "$settings"
  [ "$status" -eq 0 ]

  # …and the shared guardrails come from the base. `.permissions` alone was a
  # vacuous assertion: an empty deny/ask would satisfy it. Check the actual
  # content the base ships, so gutted permissions fail here.
  #
  # AB#535: install.sh absolutizes "$HOME/..."-spelled hook commands at render
  # time (source files keep the literal $HOME spelling on purpose — see
  # render_settings's comment), so a byte-for-byte .hooks.PreToolUse compare
  # against the base would now legitimately fail. Rewrite the base's hook
  # commands the same way before comparing, so this assertion still proves
  # "same hooks, same config" without re-testing the absolutization itself
  # (that is the AB#535 test's job, below).
  # shellcheck disable=SC2016  # literal $HOME/ prefix inside a jq string, not a shell expansion
  run jq -e --slurpfile b "${REPO_ROOT}/home/settings.base.json" --arg home "$FAKE_HOME" \
    '((($b[0].permissions.ask  // []) - (.permissions.ask  // [])) | length == 0)
     and ((($b[0].permissions.deny // []) - (.permissions.deny // [])) | length == 0)
     and (.hooks.PreToolUse == ($b[0].hooks.PreToolUse
          | map(.hooks |= map(.command |=
              (if startswith("$HOME/") then $home + "/" + ltrimstr("$HOME/") else . end)))))' "$settings"
  [ "$status" -eq 0 ]

  # and the base genuinely asserts something, so the above cannot pass trivially
  run jq -e '(.permissions.ask | length) > 0 and (.permissions.deny | length) > 0
             and (.hooks.PreToolUse | length) > 0' "${REPO_ROOT}/home/settings.base.json"
  [ "$status" -eq 0 ]

  # the overlay-only keys must not exist in the tracked base
  run jq -e 'has("model") or has("effortLevel") or has("tui")' "${REPO_ROOT}/home/settings.base.json"
  [ "$status" -ne 0 ]
}

@test "AB#535: generated settings.json hook commands expand to executable files with CLAUDE_CONFIG_DIR unset" {
  # The regression: every hook command was wired as "$CLAUDE_CONFIG_DIR/hooks/...".
  # CLAUDE_CONFIG_DIR is unset in the real hook execution environment, so the
  # command actually expanded to "/hooks/foo.sh" -> sh exit 127 -> Claude Code
  # treats that as non-blocking -> every governance hook failed open, silently.
  # This test simulates the real hook env (HOME set, CLAUDE_CONFIG_DIR
  # deliberately unset) and asserts every wired command actually resolves to an
  # executable file, exactly as Claude Code itself would try to run it.
  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  settings="$FAKE_HOME/.claude/settings.json"
  [ -f "$settings" ]

  mapfile -t hook_cmds < <(jq -r '[.hooks[]?[]?.hooks[]?.command] | .[]' "$settings")
  [ "${#hook_cmds[@]}" -gt 0 ]

  # render_settings absolutizes at render time: sources keep the literal
  # "$HOME/..." spelling, but the GENERATED settings.json must carry the real
  # path so a shell that never expands $HOME (a non-interactive `sh -c` with a
  # bare, unquoted-in-JSON string, or anything reading the command verbatim)
  # still resolves it. Assert every generated command starts with the real
  # fake-HOME, proving absolutization actually ran rather than the test above
  # merely tolerating either spelling.
  for cmd in "${hook_cmds[@]}"; do
    case "$cmd" in
      "$FAKE_HOME"/*) : ;;
      *) echo "generated hook command was not absolutized to \$HOME: $cmd" ; return 1 ;;
    esac
  done

  for cmd in "${hook_cmds[@]}"; do
    # No shell metacharacters expected in these commands; a plain expand+test
    # is sufficient and avoids re-implementing a shell. This is now enforced,
    # not just assumed: scripts/validate-config.sh's classify_hook_cmd
    # constrains the post-prefix remainder to a plain $HOME/.claude/hooks/NAME.sh
    # filename (no path separators, no "..", no other shell metacharacters) —
    # see AB#535's traversal follow-up.
    run env -u CLAUDE_CONFIG_DIR HOME="$FAKE_HOME" sh -c "test -x \"$cmd\""
    if [ "$status" -ne 0 ]; then
      echo "hook command did not resolve to an executable with CLAUDE_CONFIG_DIR unset: $cmd"
    fi
    [ "$status" -eq 0 ]
  done
}

@test "the transitional root settings.json is a real file identical to home/settings.base.json" {
  # NOT a symlink: until install.sh has run, ~/.claude is still the whole-repo
  # symlink, so Claude Code writing settings.json would follow the link and
  # rewrite the TRACKED base — which the next `git add -A` would commit.
  [ ! -L "${REPO_ROOT}/settings.json" ]
  [ -f "${REPO_ROOT}/settings.json" ]
  cmp "${REPO_ROOT}/settings.json" "${REPO_ROOT}/home/settings.base.json"
}

@test "install.sh --dry-run is pure even without --no-mcp" {
  # Dry-run must not read secrets or touch the MCP registry. Previously it
  # sourced secrets.env before checking the mode, so a config file became an
  # execution sink on a supposedly read-only run.
  # With no store, and with one (AB#1056).
  rm -rf "$CLAUDE_HARNESS_STORE"
  run bash "$WS/scripts/install.sh" --dry-run --release "$REL"
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_HOME/.claude" ]
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$SCRATCH_PARENT/origin.git"
  run bash "$WS/scripts/install.sh" --dry-run --release "$REL"
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_HOME/.claude" ]
}

@test "install.sh never executes the contents of secrets.env" {
  # `. secrets.env` runs the file. Parse it instead: a command substitution in
  # a value must be inert text, never executed.
  bash "$WS/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  canary="$FAKE_HOME/pwned"
  cat >"$FAKE_HOME/.claude/secrets.env" <<EOF
# a comment
AZURE_DEVOPS_ORG_URL=https://dev.azure.com/example
AZURE_DEVOPS_PAT=\$(touch "$canary")
EOF
  chmod 600 "$FAKE_HOME/.claude/secrets.env"

  run bash "$WS/scripts/install.sh"
  [ "$status" -eq 0 ]
  [ ! -e "$canary" ]
}

@test "install.sh reads secrets.env values without expansion or quote artifacts" {
  # Exercise the parser directly: quoting, comments, blank lines, 'export',
  # and last-assignment-wins must all behave, with no shell expansion.
  bash "$WS/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  cat >"$FAKE_HOME/.claude/secrets.env" <<'EOF'

# leading comment
export AZURE_DEVOPS_ORG_URL="https://dev.azure.com/quoted"
AZURE_DEVOPS_DEFAULT_PROJECT='SingleQuoted'
AZURE_DEVOPS_PAT=first
AZURE_DEVOPS_PAT=$HOME-not-expanded
EOF
  chmod 600 "$FAKE_HOME/.claude/secrets.env"

  # install.sh only runs its main block when executed, so it can be sourced here
  # to exercise the parser directly.
  run bash -c "source '${REPO_ROOT}/scripts/install.sh'
               read_env_value '$FAKE_HOME/.claude/secrets.env' AZURE_DEVOPS_ORG_URL
               echo
               read_env_value '$FAKE_HOME/.claude/secrets.env' AZURE_DEVOPS_DEFAULT_PROJECT
               echo
               read_env_value '$FAKE_HOME/.claude/secrets.env' AZURE_DEVOPS_PAT"
  [ "${lines[0]}" = "https://dev.azure.com/quoted" ]
  [ "${lines[1]}" = "SingleQuoted" ]
  [ "${lines[2]}" = '$HOME-not-expanded' ]
}

@test "install.sh is idempotent and --check passes afterwards" {
  bash "$WS/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  before="$(cd "$FAKE_HOME/.claude" && find . | sort && cat settings.json)"
  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  after="$(cd "$FAKE_HOME/.claude" && find . | sort && cat settings.json)"
  [ "$before" = "$after" ]

  run bash "$WS/scripts/install.sh" --check
  [ "$status" -eq 0 ]
}

@test "install.sh --check fails on an uninstalled HOME" {
  run bash "$WS/scripts/install.sh" --check
  [ "$status" -ne 0 ]
}

@test "install.sh registers the MCP server without writing any secret into the config" {
  # AB#522: the azure-devops MCP now authenticates via a locally logged-in
  # `az` CLI session (AZURE_DEVOPS_AUTH_METHOD=azure-cli) instead of a
  # by-reference PAT — there is no secret to keep out of the config anymore,
  # but the assertion that none appears still holds.
  command -v claude >/dev/null 2>&1 || skip "claude CLI not on PATH"
  bash "$WS/scripts/install.sh" --no-mcp --release "$REL" >/dev/null

  secret='SUPERSECRET-PAT-VALUE-do-not-store'
  cat >"$FAKE_HOME/.claude/secrets.env" <<EOF2
AZURE_DEVOPS_ORG_URL=https://dev.azure.com/example
AZURE_DEVOPS_DEFAULT_PROJECT=Example
AZURE_DEVOPS_PAT=$secret
EOF2
  chmod 600 "$FAKE_HOME/.claude/secrets.env"

  run bash "$WS/scripts/install.sh"
  [ "$status" -eq 0 ]

  # registered at all…
  run jq -e '.mcpServers."azure-devops"' "$FAKE_HOME/.claude.json"
  [ "$status" -eq 0 ]
  # …with azure-cli auth, no PAT key at all
  run jq -r '.mcpServers."azure-devops".env.AZURE_DEVOPS_AUTH_METHOD' "$FAKE_HOME/.claude.json"
  [ "$output" = 'azure-cli' ]
  run jq -e '.mcpServers."azure-devops".env.AZURE_DEVOPS_PAT' "$FAKE_HOME/.claude.json"
  [ "$status" -ne 0 ]
  # the secret appears nowhere in the written config
  run grep -qF "$secret" "$FAKE_HOME/.claude.json"
  [ "$status" -ne 0 ]
  # and the package is version-pinned rather than floating on latest
  run jq -r '.mcpServers."azure-devops".args | join(" ")' "$FAKE_HOME/.claude.json"
  grep -qE '@[0-9]+\.[0-9]+\.[0-9]+' <<<"$output"
}

@test "the pinned MCP package version actually resolves on npm" {
  # A pin that does not exist is NOT "safely pinned": npx fails E404 so the
  # server is dead on arrival, and the unpublished version is a supply-chain
  # slot someone else can later claim. The first pin shipped here (0.1.44) was
  # never published, so "is it pinned" was not a strong enough assertion.
  command -v npm >/dev/null 2>&1 || skip "npm not on PATH"

  pkg="$(grep -E "^AZDO_MCP_PKG=" "${REPO_ROOT}/scripts/install.sh" | cut -d"'" -f2)"
  [ -n "$pkg" ]
  # an exact version, not a range or a dist-tag
  grep -qE '@[0-9]+\.[0-9]+\.[0-9]+$' <<<"$pkg"

  # HOME is a fresh temp dir here, so npm has a cold cache and may emit notices
  # on stdout alongside the version. Match the version as a LINE rather than
  # comparing whole output — an earlier exact-equality form was flaky for
  # exactly this reason, and a flaky supply-chain assertion is worthless.
  run npm view "$pkg" version
  if [ "$status" -ne 0 ]; then
    # Distinguish "this version does not exist" (a real failure) from "npm is
    # unreachable" (skip, never a silent pass).
    if grep -qiE 'E404|404 Not Found|no match(ing)? version' <<<"$output"; then
      echo "pinned package does not exist on npm: $pkg"
      echo "$output"
      return 1
    fi
    skip "npm unreachable (offline?)"
  fi
  grep -qxF "${pkg##*@}" <<<"$output"
}

@test "read_env_value handles trailing comments, indentation and CRLF" {
  # These three were documented in the parser's comment but not implemented:
  # an unquoted trailing comment leaked into the value, a leading tab/space
  # stopped the key from matching, and a CRLF file glued \r onto every value —
  # which would have been sent as part of the PAT.
  bash "$WS/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  f="$FAKE_HOME/env-fidelity"
  printf 'PLAIN=abc # trailing note\r\n'          >"$f"
  printf '\tINDENTED=tabbed\r\n'                 >>"$f"
  printf '  SPACED=leading-spaces\n'             >>"$f"
  printf 'HASHY=tok#not-a-comment\n'             >>"$f"
  printf 'QUOTED="abc" # after the quotes\n'     >>"$f"
  printf 'EMPTY=\n'                              >>"$f"

  read_one() {
    bash -c "source '${REPO_ROOT}/scripts/install.sh'; read_env_value '$f' '$1'"
  }

  [ "$(read_one PLAIN)"    = "abc" ]
  [ "$(read_one INDENTED)" = "tabbed" ]
  [ "$(read_one SPACED)"   = "leading-spaces" ]
  # a '#' not preceded by whitespace belongs to the value — tokens contain them
  [ "$(read_one HASHY)"    = "tok#not-a-comment" ]
  [ "$(read_one QUOTED)"   = "abc" ]
  [ "$(read_one EMPTY)"    = "" ]
}

@test "secret-env.sh prints exactly one value and never executes the file" {
  f="$FAKE_HOME/secrets-under-test"
  canary="$FAKE_HOME/secret-env-pwned"
  cat >"$f" <<EOF2
# comment line

export AZURE_DEVOPS_ORG_URL="https://dev.azure.com/example"
AZURE_DEVOPS_PAT=\$(touch "$canary")
BACKTICK=\`touch "$canary"\`
PLAIN=value # note
EOF2

  run env SECRETS_FILE="$f" bash "${REPO_ROOT}/scripts/secret-env.sh" AZURE_DEVOPS_ORG_URL
  [ "$status" -eq 0 ]
  [ "$output" = "https://dev.azure.com/example" ]

  # injection payloads are returned as inert text, not run
  run env SECRETS_FILE="$f" bash "${REPO_ROOT}/scripts/secret-env.sh" AZURE_DEVOPS_PAT
  [ "$status" -eq 0 ]
  [ ! -e "$canary" ]
  run env SECRETS_FILE="$f" bash "${REPO_ROOT}/scripts/secret-env.sh" BACKTICK
  [ "$status" -eq 0 ]
  [ ! -e "$canary" ]

  run env SECRETS_FILE="$f" bash "${REPO_ROOT}/scripts/secret-env.sh" PLAIN
  [ "$output" = "value" ]

  # exactly one line of output — nothing else leaks
  run env SECRETS_FILE="$f" bash "${REPO_ROOT}/scripts/secret-env.sh" PLAIN
  [ "${#lines[@]}" -eq 1 ]
}

@test "secret-env.sh exits non-zero for a missing key, a missing file and bad usage" {
  f="$FAKE_HOME/secrets-small"
  printf 'PRESENT=1\n' >"$f"

  run env SECRETS_FILE="$f" bash "${REPO_ROOT}/scripts/secret-env.sh" ABSENT
  [ "$status" -eq 3 ]
  run env SECRETS_FILE="$FAKE_HOME/nope" bash "${REPO_ROOT}/scripts/secret-env.sh" PRESENT
  [ "$status" -eq 2 ]
  run env SECRETS_FILE="$f" bash "${REPO_ROOT}/scripts/secret-env.sh"
  [ "$status" -eq 1 ]
}

@test "no shipped guidance tells the user to source secrets.env" {
  # `set -a; . ~/.claude/secrets.env; set +a` in a shell rc re-creates the very
  # execution sink the parser removed, at every shell start, and exports every
  # secret to every child process. scripts/secret-env.sh replaced it.
  #
  # Uses `run` + status rather than a bare `! grep`: bash exempts !-inverted
  # commands from set -e, so the bare form could never fail the test — appending
  # the sourcing line to README.md left it green.
  #
  # The docs deliberately QUOTE the bad recipe in order to forbid it, so a bare
  # pattern match would flag our own prohibitions. Drop lines that negate it and
  # assert on what remains: any surviving hit is guidance to actually do it.
  run bash -c "grep -rnE '(set -a;?[[:space:]]*)?\.[[:space:]]+[^[:space:]]*secrets\.env' \
                 '${REPO_ROOT}/README.md' '${REPO_ROOT}/scripts/install.sh' '${REPO_ROOT}/docs' \
               | grep -vEi 'do([[:space:]]|\*)*not|don.t|never|without|instead of'"
  [ "$status" -ne 0 ]

  # AB#522: install.sh's azure-devops MCP registration no longer exports any
  # secret (AZURE_DEVOPS_AUTH_METHOD=azure-cli needs none), so install.sh no
  # longer has a reason to point at secret-env.sh. The tool itself, and its
  # general-purpose documentation, still stand for other secrets (e.g. FIGMA_PAT).
  grep -qF 'secret-env.sh' "${REPO_ROOT}/README.md"
}

@test "AB#523 (round 3): the hooksPath snapshot/restore functions round-trip a SET value (scratch clone, non-destructively)" {
  # Exercises the snapshot/restore pair on a SET value.
  # AB#1037: install.sh writes core.hooksPath only in the clone it runs from,
  # and every install in this file runs from the throwaway clone WS (a rollout
  # of the fixture's release cannot run from the real checkout, whose origin
  # does not carry it). So the round trip is proved where the mutation happens:
  # WS, with a SET value planted that install.sh is known to rewrite — the
  # absolute spelling of its own scripts/git-hooks, as Claude Code's worktree
  # creation writes it. Unlike a value read off the real checkout, it is never
  # unset (no skip) and never already canonical, so the restore below always
  # has a real mutation to undo.
  local before after snap
  before="$WS/scripts/git-hooks"
  git -C "$WS" config --local core.hooksPath "$before"

  snap="$(mktemp "${TMPDIR:-/tmp}/install-bats-snap.XXXXXX")"
  hookspath_snapshot_capture "$WS" "$snap"

  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  # sanity: the mutation this test guards against actually happens
  run git -C "$WS" config --local --get core.hooksPath
  [ "$status" -eq 0 ]
  [ "$output" = "scripts/git-hooks" ]

  hookspath_snapshot_restore "$WS" "$snap"

  after="$(git -C "$WS" config --local --get core.hooksPath 2>/dev/null || true)"
  [ "$after" = "$before" ]
}

@test "AB#523 (round 3): the hooksPath snapshot/restore functions round-trip an UNSET value (scratch repo)" {
  # The UNSET half of the invariant PR review asked to prove — done against a
  # scratch clone, never the real checkout, since deliberately unsetting
  # core.hooksPath there first would be exactly the kind of real-repo
  # destructive setup this file's own A2 fix (make_scratch_repo) exists to
  # avoid.
  make_scratch_repo
  git -C "$SCRATCH_REPO" config --local --unset core.hooksPath 2>/dev/null || true

  local snap
  snap="$(mktemp "${TMPDIR:-/tmp}/install-bats-snap.XXXXXX")"
  hookspath_snapshot_capture "$SCRATCH_REPO" "$snap"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$status" -eq 0 ]
  [ "$output" = "scripts/git-hooks" ]

  hookspath_snapshot_restore "$SCRATCH_REPO" "$snap"

  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$status" -ne 0 ]
}

@test "AB#523: install.sh wires core.hooksPath to scripts/git-hooks" {
  # Runs against a throwaway clone (make_scratch_repo), NOT the real checkout:
  # an earlier version of this test ran install.sh straight against $REPO_ROOT,
  # which mutates the developer's own .git/config as a side effect of running
  # the test suite — exactly what security review flagged (A2). A clone gives
  # install.sh a real git repo to configure without that blast radius.
  make_scratch_repo

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$status" -eq 0 ]
  [ "$output" = "scripts/git-hooks" ]

  [ -x "$SCRATCH_REPO/scripts/git-hooks/pre-commit" ]
}

@test "AB#523: install.sh --check reports the git-hooks wiring" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "$output"
  [[ "$output" == *"core.hooksPath is scripts/git-hooks"* ]]
  [[ "$output" == *"scripts/git-hooks/pre-commit is executable"* ]]
}

@test "AB#523: install.sh names the shadowed hook and refuses to clobber a real pre-existing one" {
  # B3: an unset core.hooksPath is not "nothing to lose" — git's own default
  # hooks dir may already hold a real hook (Husky, commit signing, git-lfs,
  # another scanner). install.sh must refuse to repoint over it, and name what
  # it would have shadowed.
  make_scratch_repo
  mkdir -p "$SCRATCH_REPO/.git/hooks"
  printf '#!/bin/sh\nexit 0\n' >"$SCRATCH_REPO/.git/hooks/pre-commit"
  chmod +x "$SCRATCH_REPO/.git/hooks/pre-commit"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -ne 0 ]
  [[ "$output" == *"already holds a real hook"* ]]
  [[ "$output" == *"pre-commit"* ]]

  # untouched: still unset, the pre-existing hook still there
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$status" -ne 0 ]
  [ -x "$SCRATCH_REPO/.git/hooks/pre-commit" ]
}

@test "AB#523: hookspath_has_real_hook distinguishes stock hooks from a real custom one" {
  # A unit test against the helper, NOT a full install.sh run: a full run that
  # deliberately points core.hooksPath at a throwaway dir and then has to
  # restore it is one aborted assertion away from leaving a mutated git config
  # behind. Sourcing (see install.sh's own "Run main only when executed"
  # comment) calls the helper directly with no such risk. Sourced against the
  # REAL install.sh (not a clone) purely to get its function definitions —
  # this test never invokes install.sh's own git-config-writing code path.
  # shellcheck disable=SC1090
  source "${REPO_ROOT}/scripts/install.sh"

  run hookspath_has_real_hook ""
  [ "$status" -ne 0 ]

  run hookspath_has_real_hook "$FAKE_HOME/does-not-exist"
  [ "$status" -ne 0 ]

  local stock="$FAKE_HOME/stock-hooks"
  mkdir -p "$stock"
  printf '' >"$stock/pre-commit.sample"
  run hookspath_has_real_hook "$stock"
  [ "$status" -ne 0 ]

  local custom="$FAKE_HOME/custom-hooks"
  mkdir -p "$custom"
  printf '#!/bin/sh\nexit 0\n' >"$custom/pre-commit"
  chmod +x "$custom/pre-commit"
  run hookspath_has_real_hook "$custom"
  [ "$status" -eq 0 ]
}

@test "AB#523: a RELATIVE or ~/ core.hooksPath holding a real hook is refused even when install.sh runs from another cwd" {
  # security review's reproduced clobber: core.hooksPath=.husky, judged from
  # cwd=/tmp instead of the repo, read as "no real hook" and got silently
  # repointed. The `~/` spelling once hit an unreachable case arm the same way.
  # install.sh no longer interprets the value at all (git reports the hooks
  # dir), so this is now asserted end to end on a scratch clone.
  make_scratch_repo
  local value dir
  for value in ".husky" "~/tilde-hooks"; do
    case "$value" in
      .husky) dir="$SCRATCH_REPO/.husky" ;;
      *)      dir="$FAKE_HOME/tilde-hooks" ;;
    esac
    mkdir -p "$dir"
    printf '#!/bin/sh\nexit 0\n' >"$dir/pre-commit"
    chmod +x "$dir/pre-commit"
    git -C "$SCRATCH_REPO" config --local core.hooksPath "$value"

    # `run` executes this in a subshell, so the `cd` cannot leak
    apply_from_wrong_cwd() {
      cd "$SCRATCH_PARENT" || return 2
      bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
    }
    run apply_from_wrong_cwd
    echo "apply with core.hooksPath='$value':"; echo "$output"
    [ "$status" -ne 0 ]
    [[ "$output" == *"already holds a real hook"*"resolve by hand"* ]]
    run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
    [ "$output" = "$value" ]
  done
}

# ── AB#706: core.hooksPath is compared by canonical path, not by string ──────
# Claude Code's worktree creation rewrites the shared .git/config's
# core.hooksPath to the ABSOLUTE path of <repo>/scripts/git-hooks. A string
# compare against "scripts/git-hooks" then made --check FAIL and sent apply
# into "holds a real hook — resolve by hand" (the directory does hold one: our
# own pre-commit). Every install.sh run below targets a scratch clone
# (make_scratch_repo), never the real checkout.

# Plants core.hooksPath=VALUE on the scratch repo, runs --check and then apply
# via INSTALLER, and asserts both treat VALUE as ours: --check green but WARNing
# (VALUE is never the canonical spelling here — a non-canonical one can be
# repointed later, so it is not a plain ok), apply green, and the value
# normalised to the canonical relative spelling.
# $1 = install.sh to invoke (physical, or through a symlink), $2 = VALUE.
assert_hookspath_value_is_ours() {
  local installer="$1" value="$2"
  # Prime ~/.claude through the SAME installer spelling first: the projection
  # check compares link targets against $REPO_DIR as spelled, so a projection
  # made via the physical path reads as stale when checked via a symlinked
  # toplevel. That would fail --check's status for a reason unrelated to the
  # hooks; priming keeps the status assertion about core.hooksPath alone.
  bash "$installer" --no-mcp --release "$REL" >/dev/null
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$value"

  run bash "$installer" --check-workspace
  echo "--check with core.hooksPath='$value':"; echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warn: core.hooksPath is '$value' — the same directory as scripts/git-hooks"* ]]
  [[ "$output" != *"ok:   core.hooksPath"* ]]
  [[ "$output" != *"FAIL: core.hooksPath"* ]]

  run bash "$installer" --no-mcp --release "$REL"
  echo "apply with core.hooksPath='$value':"; echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" != *"resolve by hand"* ]]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$output" = "scripts/git-hooks" ]
}

@test "AB#706: an absolute core.hooksPath to the repo's own scripts/git-hooks passes --check and apply normalises it" {
  make_scratch_repo

  assert_hookspath_value_is_ours "$SCRATCH_REPO/scripts/install.sh" "$SCRATCH_REPO/scripts/git-hooks"
  # other spellings of the same directory: trailing slash, ./-prefixed relative
  assert_hookspath_value_is_ours "$SCRATCH_REPO/scripts/install.sh" "$SCRATCH_REPO/scripts/git-hooks/"
  assert_hookspath_value_is_ours "$SCRATCH_REPO/scripts/install.sh" "./scripts/git-hooks"
}

@test "AB#706: the canonical compare sees through a symlinked spelling of the value or the repo toplevel" {
  make_scratch_repo
  local link="$SCRATCH_PARENT/link"
  ln -s "$SCRATCH_REPO" "$link"

  # value spelled through the symlink, repo reached physically
  assert_hookspath_value_is_ours "$SCRATCH_REPO/scripts/install.sh" "$link/scripts/git-hooks"
  # value physical, repo toplevel reached through the symlink (REPO_DIR is a
  # logical `pwd`, so it is then spelled via the link)
  assert_hookspath_value_is_ours "$link/scripts/install.sh" "$SCRATCH_REPO/scripts/git-hooks"
  # both through the symlink
  assert_hookspath_value_is_ours "$link/scripts/install.sh" "$link/scripts/git-hooks"
}

@test "AB#706: a DIFFERENT directory holding a real hook still fails resolve-by-hand, even a lookalike copy" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null

  # a lookalike: same trailing path, same hook content, different directory
  local other="$SCRATCH_PARENT/other/scripts/git-hooks"
  mkdir -p "$other"
  cp "$SCRATCH_REPO/scripts/git-hooks/pre-commit" "$other/pre-commit"
  chmod +x "$other/pre-commit"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$other"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL: core.hooksPath is '$other' (expected scripts/git-hooks)"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"holds a real hook"*"resolve by hand"* ]]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$output" = "$other" ]
}

@test "AB#706: a nonexistent core.hooksPath directory reads as not ours, and the rest of the hooks check still runs" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local gone="$SCRATCH_PARENT/does-not-exist/scripts/git-hooks"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$gone"

  # --check: not ours, so the existing FAIL line, and the checks after it are
  # still reached. A regression guard on the observable output only: it does
  # not prove anything about set -e inside the compare (a compare that aborted
  # the hooks section early and one that never could look the same here as
  # long as the later lines print).
  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL: core.hooksPath is '$gone' (expected scripts/git-hooks)"* ]]
  [[ "$output" == *"scripts/git-hooks/pre-commit is executable"* ]]

  # apply: unchanged behaviour — it holds no real hook, so it is safe to repoint
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"holds no real hook — safe to repoint"* ]]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$output" = "scripts/git-hooks" ]
}

@test "AB#706: git_hooks_dir_is_ours judges the directory git searches, and fails closed when git cannot answer or our hook is missing" {
  # Unit test of the oracle against a SCRATCH repo: install.sh is sourced only
  # for its function definitions, then REPO_DIR is pointed at the clone, so
  # every git config write below lands in the clone, never the real checkout.
  make_scratch_repo
  # shellcheck disable=SC1090
  source "${REPO_ROOT}/scripts/install.sh"
  REPO_DIR="$SCRATCH_REPO"

  git -C "$SCRATCH_REPO" config --local --unset core.hooksPath 2>/dev/null || true
  run git_hooks_dir_is_ours                       # unset: git searches .git/hooks
  [ "$status" -eq 1 ]
  git -C "$SCRATCH_REPO" config --local core.hooksPath scripts
  run git_hooks_dir_is_ours
  [ "$status" -eq 1 ]
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$FAKE_HOME/does-not-exist"
  run git_hooks_dir_is_ours
  [ "$status" -eq 1 ]
  git -C "$SCRATCH_REPO" config --local core.hooksPath scripts/git-hooks
  run git_hooks_dir_is_ours
  [ "$status" -eq 0 ]
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$SCRATCH_REPO/scripts/git-hooks"
  run git_hooks_dir_is_ours
  [ "$status" -eq 0 ]

  # B1: a FILE match is not a directory match — our pre-commit symlinked or
  # hardlinked into another directory leaves that directory not ours
  local foreign="$SCRATCH_PARENT/foreign-hooks"
  mkdir -p "$foreign"
  ln -s "$SCRATCH_REPO/scripts/git-hooks/pre-commit" "$foreign/pre-commit"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$foreign"
  run git_hooks_dir_is_ours
  [ "$status" -eq 1 ]
  rm "$foreign/pre-commit"
  ln "$SCRATCH_REPO/scripts/git-hooks/pre-commit" "$foreign/pre-commit"
  run git_hooks_dir_is_ours
  [ "$status" -eq 1 ]

  # an older git (< 2.31) does not reject --path-format: rev-parse echoes the
  # unknown flag back and exits 0. That is "git could not answer" (2), not a
  # path to compare — and never a silent fallback to a string compare.
  # It is a git on PATH, not a shell function: install.sh runs git under a time
  # limit, through perl, which sees no function (SR-62).
  local old_git="$SCRATCH_PARENT/old-git" path="$PATH"
  mkdir "$old_git"
  cat > "$old_git/git" <<SH
#!/bin/sh
case " \$* " in
  *" rev-parse --path-format=absolute "*) printf '%s\n' '--path-format=absolute' 'scripts/git-hooks'; exit 0 ;;
esac
exec "$(type -P git)" "\$@"
SH
  chmod +x "$old_git/git"
  PATH="$old_git:$path"
  run git_hooks_dir_is_ours
  [ "$status" -eq 2 ]
  PATH="$path"

  # rev-parse failing outright (not a repo) is also 2
  REPO_DIR="$FAKE_HOME"
  run git_hooks_dir_is_ours
  [ "$status" -eq 2 ]
  REPO_DIR="$SCRATCH_REPO"

  # our pre-commit missing: nothing can be ours, even the canonical value
  rm "$SCRATCH_REPO/scripts/git-hooks/pre-commit"
  git -C "$SCRATCH_REPO" config --local core.hooksPath scripts/git-hooks
  run git_hooks_dir_is_ours
  [ "$status" -eq 3 ]
}

@test "AB#706: a ~/-prefixed core.hooksPath that resolves to the repo's scripts/git-hooks is ours" {
  make_scratch_repo
  # The scratch repo is $SCRATCH_PARENT/repo, so with HOME there "~/repo/..."
  # names the repo's own hooks dir. git expands the leading ~/ itself.
  export HOME="$SCRATCH_PARENT"
  assert_hookspath_value_is_ours "$SCRATCH_REPO/scripts/install.sh" "~/repo/scripts/git-hooks"
}

@test "AB#706: a spelling of the same directory containing spaces (via a symlink) is ours" {
  make_scratch_repo
  local link="$SCRATCH_PARENT/my linked repo"
  ln -s "$SCRATCH_REPO" "$link"
  assert_hookspath_value_is_ours "$SCRATCH_REPO/scripts/install.sh" "$link/scripts/git-hooks"
  assert_hookspath_value_is_ours "$link/scripts/install.sh" "$link/scripts/git-hooks/"
}

@test "AB#706: --dry-run with a differently spelled same-directory core.hooksPath changes nothing" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local abs="$SCRATCH_REPO/scripts/git-hooks"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$abs"

  run bash "$SCRATCH_REPO/scripts/install.sh" --dry-run --release "$REL"
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" != *"resolve by hand"* ]]
  # it reached the normalising branch and announced the write it would make…
  [[ "$output" == *"the same directory as scripts/git-hooks, spelled differently"* ]]
  [[ "$output" == *"→   git config --local core.hooksPath scripts/git-hooks"* ]]
  # …and did not make it
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$output" = "$abs" ]
}

@test "AB#706: a symlink to a DIFFERENT directory holding a real hook still fails resolve-by-hand" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local other="$SCRATCH_PARENT/elsewhere"
  mkdir -p "$other"
  printf '#!/bin/sh\nexit 0\n' > "$other/pre-commit"; chmod +x "$other/pre-commit"
  local link="$SCRATCH_PARENT/hooks-link"
  ln -s "$other" "$link"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$link"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL: core.hooksPath is '$link'"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"holds a real hook"*"resolve by hand"* ]]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$output" = "$link" ]
}

# ── AB#706: git, not a re-implementation, decides "ours" ──────────────────────
# Each case below once read as "ok" in --check while git ran a different hook
# (or none): a script-side re-resolution of the value missed one of git's
# rules. install.sh now asks git (`rev-parse --git-path hooks/pre-commit`).

# --check must FAIL the hooksPath line and must not call it ours in any form.
assert_check_hookspath_not_ours() {
  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "--check:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL: core.hooksPath is "* ]]
  [[ "$output" != *"ok:   core.hooksPath"* ]]
  [[ "$output" != *"the same directory as scripts/git-hooks"* ]]
}

# Sets RAW to `git config --local --get core.hooksPath`'s output byte-exact,
# git's own record-terminating newline included (so the canonical value reads
# as $'scripts/git-hooks\n'). A plain `$(…)` strips trailing newlines — the very
# thing one test below needs to see — so the sentinel keeps them, and RAW is
# a variable, not printed, so no second substitution strips them again.
raw_local_hookspath() {
  RAW="$(git -C "$SCRATCH_REPO" config --local --get core.hooksPath; printf x)"
  RAW="${RAW%x}"
}

@test "AB#706: a ~user/ core.hooksPath is where GIT expands it, not a planted in-repo '~user' path" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local user value
  user="$(id -un)"
  value="~$user/.ab706-planted/scripts/git-hooks"
  # the plant: an in-repo directory literally named "~<user>" whose path,
  # read as repo-relative, reaches our own hooks dir
  mkdir -p "$SCRATCH_REPO/~$user/.ab706-planted/scripts"
  ln -s "$SCRATCH_REPO/scripts/git-hooks" "$SCRATCH_REPO/~$user/.ab706-planted/scripts/git-hooks"
  [ -e "$SCRATCH_REPO/$value/pre-commit" ]
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$value"
  # git itself looks under the user's real home, not the plant
  run git -C "$SCRATCH_REPO" rev-parse --path-format=absolute --git-path hooks/pre-commit
  [[ "$output" != "$SCRATCH_REPO"* ]]

  assert_check_hookspath_not_ours

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" != *"the same directory as scripts/git-hooks"* ]]
  [[ "$output" == *"holds no real hook — safe to repoint"* ]]
  raw_local_hookspath; [ "$RAW" = $'scripts/git-hooks\n' ]
}

@test "AB#706: a %(prefix)/ core.hooksPath is where GIT expands it, not a planted in-repo '%(prefix)' path" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local value="%(prefix)/git-hooks"
  mkdir -p "$SCRATCH_REPO/%(prefix)"
  ln -s "$SCRATCH_REPO/scripts/git-hooks" "$SCRATCH_REPO/%(prefix)/git-hooks"
  [ -e "$SCRATCH_REPO/$value/pre-commit" ]
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$value"
  run git -C "$SCRATCH_REPO" rev-parse --path-format=absolute --git-path hooks/pre-commit
  [[ "$output" != "$SCRATCH_REPO"* ]]

  assert_check_hookspath_not_ours
}

@test "AB#706: a core.hooksPath with a trailing newline is not ours, canonical or absolute, and apply rewrites it exactly" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local value
  for value in $'scripts/git-hooks\n' "$SCRATCH_REPO/scripts/git-hooks"$'\n'; do
    git -C "$SCRATCH_REPO" config --local core.hooksPath "$value"
    # git keeps the newline, so the hook it looks for is under "…git-hooks\n/"
    run git -C "$SCRATCH_REPO" rev-parse --path-format=absolute --git-path hooks/pre-commit
    [[ "$output" == *$'git-hooks\n/pre-commit' ]]

    assert_check_hookspath_not_ours
    # shown unambiguously, in bash's $'…' form — the value AND git's answer,
    # so the FAIL stays one line
    [[ "$output" == *"FAIL: core.hooksPath is \$'"*"git-hooks\\n' (expected scripts/git-hooks) — git looks for \$'"*"git-hooks\\n/pre-commit', not"* ]]

    run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
    echo "apply:"; echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" != *"already set"* ]]
    raw_local_hookspath; [ "$RAW" = $'scripts/git-hooks\n' ]

    run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
    [ "$status" -eq 0 ]
    [[ "$output" == *"ok:   core.hooksPath is scripts/git-hooks"* ]]
  done
}

@test "AB#706: an include.path override of core.hooksPath is seen; apply refuses instead of a no-op write" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local empty="$SCRATCH_PARENT/empty-hooks" cfg="$SCRATCH_PARENT/override.cfg"
  mkdir -p "$empty"
  printf '[core]\n\thooksPath = %s\n' "$empty" >"$cfg"
  # appended after [core], so it wins; .git/config's own value stays canonical
  git -C "$SCRATCH_REPO" config --local include.path "$cfg"
  raw_local_hookspath; [ "$RAW" = $'scripts/git-hooks\n' ]

  assert_check_hookspath_not_ours
  [[ "$output" == *"FAIL: core.hooksPath is '$empty' (from file:$cfg, overriding .git/config's 'scripts/git-hooks')"* ]]
  [[ "$output" == *"resolve by hand"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" != *"already set"* ]]
  [[ "$output" == *"install.sh only writes .git/config, so resolve by hand"* ]]
  run git -C "$SCRATCH_REPO" config --local --get include.path
  [ "$output" = "$cfg" ]
}

@test "AB#706: a config.worktree override of core.hooksPath (extensions.worktreeConfig) is seen" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local empty="$SCRATCH_PARENT/empty-hooks"
  mkdir -p "$empty"
  git -C "$SCRATCH_REPO" config --local extensions.worktreeConfig true
  git -C "$SCRATCH_REPO" config --worktree core.hooksPath "$empty"
  raw_local_hookspath; [ "$RAW" = $'scripts/git-hooks\n' ]

  assert_check_hookspath_not_ours
  [[ "$output" == *"FAIL: core.hooksPath is '$empty' (from file:.git/config.worktree, overriding .git/config's 'scripts/git-hooks')"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"resolve by hand"* ]]
  run git -C "$SCRATCH_REPO" config --worktree --get core.hooksPath
  [ "$output" = "$empty" ]
}

@test "AB#706: apply re-asks git after writing, and FAILs when an override still wins over .git/config" {
  # .git/config's own value UNSET, config.worktree pointing elsewhere: nothing
  # tells apply up front that its write will lose, so only asking git again
  # after the write can catch it.
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local empty="$SCRATCH_PARENT/empty-hooks"
  mkdir -p "$empty"
  git -C "$SCRATCH_REPO" config --local --unset core.hooksPath
  git -C "$SCRATCH_REPO" config --local extensions.worktreeConfig true
  git -C "$SCRATCH_REPO" config --worktree core.hooksPath "$empty"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL: set core.hooksPath=scripts/git-hooks in .git/config, but git still looks for '$empty/pre-commit'"*"(effective core.hooksPath from file:.git/config.worktree); resolve by hand"* ]]
}

@test "AB#706: the exact canonical string is not enough — core.worktree elsewhere means git runs another hook" {
  # The canonical spelling is relative, and git roots it at its work tree. With
  # core.worktree pointing away from $REPO_DIR, the byte-exact canonical value
  # names a different directory, so a string fast path that skipped the
  # oracle would call it ok.
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local elsewhere="$SCRATCH_PARENT/elsewhere"
  mkdir -p "$elsewhere/scripts/git-hooks"
  printf '#!/bin/sh\nexit 0\n' >"$elsewhere/scripts/git-hooks/pre-commit"
  chmod +x "$elsewhere/scripts/git-hooks/pre-commit"
  git -C "$SCRATCH_REPO" config --local core.worktree "$elsewhere"
  raw_local_hookspath; [ "$RAW" = $'scripts/git-hooks\n' ]

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "--check:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL: core.hooksPath is 'scripts/git-hooks' (expected scripts/git-hooks) — git looks for '$elsewhere/scripts/git-hooks/pre-commit'"* ]]
  [[ "$output" != *"ok:   core.hooksPath"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" != *"already set"* ]]
  [[ "$output" == *"holds a real hook"*"resolve by hand"* ]]
}

@test "AB#706: a config.worktree override that IS our dir warns on both paths and is not rewritten" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local abs="$SCRATCH_REPO/scripts/git-hooks"
  git -C "$SCRATCH_REPO" config --local extensions.worktreeConfig true
  git -C "$SCRATCH_REPO" config --worktree core.hooksPath "$abs"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "--check:"; echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warn: core.hooksPath is '$abs' (from file:.git/config.worktree"*"resolve by hand at that origin"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warn: core.hooksPath is '$abs' (from file:.git/config.worktree"* ]]
  run git -C "$SCRATCH_REPO" config --worktree --get core.hooksPath
  [ "$output" = "$abs" ]
}

@test "AB#706: Claude Code's absolute core.hooksPath keeps --check at exit 0, as a warn line rather than a plain ok" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local abs="$SCRATCH_REPO/scripts/git-hooks"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$abs"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"check passed."* ]]
  [[ "$output" == *"warn: core.hooksPath is '$abs' — the same directory as scripts/git-hooks"*"run 'bash scripts/install.sh'"* ]]
  [[ "$output" != *"ok:   core.hooksPath"* ]]
}

@test "AB#706: a core.hooksPath through an out-of-repo symlink warns, and FAILs once the symlink is repointed" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local link="$SCRATCH_PARENT/hooks-alias" empty="$SCRATCH_PARENT/empty-hooks"
  ln -s "$SCRATCH_REPO/scripts/git-hooks" "$link"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$link"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "--check:"; echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warn: core.hooksPath is '$link' — the same directory as scripts/git-hooks"* ]]
  [[ "$output" != *"ok:   core.hooksPath"* ]]

  # the reason it is only a warn: the link can be retargeted with no git
  # config change at all, and then git runs whatever it names
  mkdir -p "$empty"
  rm "$link"
  ln -s "$empty" "$link"
  assert_check_hookspath_not_ours
}

# ── AB#706: the DIRECTORY git searches decides, not a resolved file ─────────
# `--git-path hooks/pre-commit` resolves a symlinked pre-commit to its target,
# so an earlier file-level compare read "our pre-commit is linked in here" as
# "this is our directory" and repointed it — silently dropping the real hooks
# beside it — and derived the hooks dir from the TARGET's directory, so a
# pre-commit symlinked to a differently named script looked like "no real
# hook". Apply must refuse and leave core.hooksPath exactly as it was. Where a
# linked-in copy of OUR pre-commit is the trap, a REAL pre-push sits beside it
# (the hook a repoint would silently drop); the symlinked-scanner cases need
# none — the symlinked pre-commit is itself the hook at stake.

# A real, executable hook script at $1.
plant_hook() {
  mkdir -p "$(dirname "$1")"
  printf '#!/bin/sh\nexit 0\n' >"$1"
  chmod +x "$1"
}

# $1 = the hooks dir git searches, $2 = the expected .git/config value after
# the run ("" = unset), $3 = the hook in $1 that must be named as shadowed and
# survive. --check FAILs without ever calling the dir ours; apply FAILs
# "resolve by hand", names $3, writes nothing.
assert_hooks_dir_refused() {
  local dir="$1" expect="$2" hook="$3"
  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "--check:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL: core.hooksPath is "* ]]
  [[ "$output" != *"the same directory as scripts/git-hooks"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"already holds a real hook"*"resolve by hand"* ]]
  [[ "$output" == *"shadowed: "*"$dir/$hook"* ]]
  [[ "$output" != *"safe to repoint"* ]]
  [[ "$output" != *"spelled differently"* ]]
  if [ -n "$expect" ]; then
    run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
    [ "$output" = "$expect" ]
  else
    run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
    [ "$status" -ne 0 ]
  fi
  [ -x "$dir/$hook" ]
}

@test "AB#706: unset hooksPath, .git/hooks/pre-commit symlinked to a script not named pre-commit, is refused" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  git -C "$SCRATCH_REPO" config --local --unset core.hooksPath
  plant_hook "$SCRATCH_PARENT/tools/secret-scan.sh"
  ln -s "$SCRATCH_PARENT/tools/secret-scan.sh" "$SCRATCH_REPO/.git/hooks/pre-commit"
  # no other hook: the symlinked pre-commit alone must count as real
  assert_hooks_dir_refused "$SCRATCH_REPO/.git/hooks" "" pre-commit
}

@test "AB#706: a foreign hooksPath dir whose pre-commit is a symlink to a differently named script is refused" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local d="$SCRATCH_PARENT/team-hooks"
  plant_hook "$SCRATCH_PARENT/tools/secret-scan.sh"
  mkdir -p "$d"
  ln -s "$SCRATCH_PARENT/tools/secret-scan.sh" "$d/pre-commit"
  plant_hook "$d/pre-push"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$d"
  assert_hooks_dir_refused "$d" "$d" pre-push
}

@test "AB#706: OUR pre-commit symlinked into a foreign hooksPath dir does not make that dir ours" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local d="$SCRATCH_PARENT/team-hooks"
  mkdir -p "$d"
  ln -s "$SCRATCH_REPO/scripts/git-hooks/pre-commit" "$d/pre-commit"
  plant_hook "$d/pre-push"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$d"
  assert_hooks_dir_refused "$d" "$d" pre-push
}

@test "AB#706: OUR pre-commit symlinked into .git/hooks (hooksPath unset) is not ours — no 'same directory' for an unset value" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  git -C "$SCRATCH_REPO" config --local --unset core.hooksPath
  ln -s "$SCRATCH_REPO/scripts/git-hooks/pre-commit" "$SCRATCH_REPO/.git/hooks/pre-commit"
  plant_hook "$SCRATCH_REPO/.git/hooks/pre-push"
  assert_hooks_dir_refused "$SCRATCH_REPO/.git/hooks" "" pre-push
  # the unset value is reported as unset, never as a spelling of our dir
  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  [[ "$output" == *"FAIL: core.hooksPath is unset (expected scripts/git-hooks)"* ]]
}

@test "AB#706: OUR pre-commit HARDLINKED into .git/hooks or a foreign dir is not ours" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  git -C "$SCRATCH_REPO" config --local --unset core.hooksPath
  ln "$SCRATCH_REPO/scripts/git-hooks/pre-commit" "$SCRATCH_REPO/.git/hooks/pre-commit"
  plant_hook "$SCRATCH_REPO/.git/hooks/pre-push"
  assert_hooks_dir_refused "$SCRATCH_REPO/.git/hooks" "" pre-push

  # same, in a foreign dir named by core.hooksPath (same filesystem as the
  # repo, so the hardlink is possible)
  local d="$SCRATCH_PARENT/team-hooks"
  mkdir -p "$d"
  ln "$SCRATCH_REPO/scripts/git-hooks/pre-commit" "$d/pre-commit"
  plant_hook "$d/pre-push"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$d"
  assert_hooks_dir_refused "$d" "$d" pre-push
}

@test "AB#706: Claude Code's absolute main-checkout value — warn and normalise from main, a correct FAIL from a linked worktree" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local wt="$SCRATCH_PARENT/wt" abs="$SCRATCH_REPO/scripts/git-hooks"
  git -C "$SCRATCH_REPO" worktree add -q --detach "$wt"
  # the worktree checks out the committed tree; overlay the installer and hook
  # under test, exactly as the scratch repo itself is overlaid
  cp "$SCRATCH_REPO/scripts/install.sh" "$wt/scripts/install.sh"
  cp "$SCRATCH_REPO/scripts/git-hooks/pre-commit" "$wt/scripts/git-hooks/pre-commit"
  chmod +x "$wt/scripts/git-hooks/pre-commit"
  # Claude Code's worktree creation rewrites the SHARED .git/config value
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$abs"

  # from main: the same directory, spelled absolutely — warn, exit 0
  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "main --check:"; echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"warn: core.hooksPath is '$abs' — the same directory as scripts/git-hooks"* ]]

  # from the worktree: git searches MAIN's hooks dir, not this checkout's — so
  # the worktree's own (possibly different) pre-commit does not run: FAIL
  run bash "$wt/scripts/install.sh" --check-workspace
  echo "worktree --check:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL: core.hooksPath is '$abs' (expected scripts/git-hooks) — git looks for '$abs/pre-commit'"* ]]
  run bash "$wt/scripts/install.sh" --no-mcp --release "$REL"
  echo "worktree apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"resolve by hand"* ]]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$output" = "$abs" ]

  # apply from main normalises the shared value; the relative spelling then
  # resolves per checkout, so the worktree is ours too
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "main apply:"; echo "$output"
  [ "$status" -eq 0 ]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$output" = "scripts/git-hooks" ]
  run bash "$wt/scripts/install.sh" --check-workspace
  echo "worktree --check after:"; echo "$output"
  [[ "$output" == *"ok:   core.hooksPath is scripts/git-hooks"* ]]
}

@test "AB#706: an exported GIT_DIR cannot redirect the hooks step to another repository" {
  make_scratch_repo
  local other="$SCRATCH_PARENT/other"
  git init -q "$other"
  git -C "$SCRATCH_REPO" config --local --unset core.hooksPath 2>/dev/null || true
  # shellcheck disable=SC1090
  source "${REPO_ROOT}/scripts/install.sh"
  REPO_DIR="$SCRATCH_REPO"

  export GIT_DIR="$other/.git" GIT_WORK_TREE="$other"
  run install_git_hooks
  unset GIT_DIR GIT_WORK_TREE
  echo "$output"
  [[ "$output" != *"FAIL:"* ]]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$output" = "scripts/git-hooks" ]
  run git -C "$other" config --local --get core.hooksPath
  [ "$status" -ne 0 ]
}

@test "AB#706: our pre-commit missing is reported once, and apply leaves core.hooksPath alone" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local abs="$SCRATCH_REPO/scripts/git-hooks"
  git -C "$SCRATCH_REPO" config --local core.hooksPath "$abs"
  rm "$SCRATCH_REPO/scripts/git-hooks/pre-commit"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "--check:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"core.hooksPath not judged: scripts/git-hooks/pre-commit is missing"* ]]
  [[ "$output" == *"FAIL: scripts/git-hooks/pre-commit is missing or not executable"* ]]
  [[ "$output" == *"check FAILED (1 problem(s))"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"install FAILED (1 problem(s))"* ]]
  [[ "$output" != *"→   git config --local core.hooksPath"* ]]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$output" = "$abs" ]
}

# ── AB#706: the kernel's view of the hooks dir, env-supplied values, the write ─

@test "AB#706: a hooksPath with '..' after a FILE or a missing component is not ours, though git's absolute form collapses it" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  [ -f "$SCRATCH_REPO/README.md" ]
  local value
  for value in "README.md/../scripts/git-hooks" "nonexistent/../scripts/git-hooks"; do
    git -C "$SCRATCH_REPO" config --local core.hooksPath "$value"
    # git's forgiving realpath says "our dir"…
    run git -C "$SCRATCH_REPO" rev-parse --path-format=absolute --git-path hooks
    [ "$output" = "$SCRATCH_REPO/scripts/git-hooks" ]
    # …but git's own hook lookup finds nothing there
    run git -C "$SCRATCH_REPO" hook run pre-commit
    [ "$status" -ne 0 ]
    [[ "$output" == *"cannot find a hook named pre-commit"* ]]

    assert_check_hookspath_not_ours
    [[ "$output" == *"git looks for '$SCRATCH_REPO/$value/pre-commit'"* ]]

    # nothing real lives at the kernel path, so apply may repoint
    run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
    echo "apply:"; echo "$output"
    [ "$status" -eq 0 ]
    [[ "$output" == *"holds no real hook — safe to repoint"* ]]
    run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
    [ "$output" = "scripts/git-hooks" ]
  done
}

@test "AB#706: the same '..' spelling from an include.path is refused on both paths, not a warn-only exit 0" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local cfg="$SCRATCH_PARENT/dotdot.cfg"
  printf '[core]\n\thooksPath = README.md/../scripts/git-hooks\n' >"$cfg"
  git -C "$SCRATCH_REPO" config --local include.path "$cfg"

  assert_check_hookspath_not_ours
  [[ "$output" == *"resolve by hand at that origin"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"install.sh only writes .git/config, so resolve by hand"* ]]
  [[ "$output" != *"warn: core.hooksPath"* ]]
  run git -C "$SCRATCH_REPO" config --local --get include.path
  [ "$output" = "$cfg" ]
}

@test "AB#706: a core.hooksPath supplied by the environment (GIT_CONFIG_COUNT, GIT_CONFIG_GLOBAL) is refused and never written over" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  git -C "$SCRATCH_REPO" config --local --unset core.hooksPath
  plant_hook "$SCRATCH_REPO/.git/hooks/pre-push"
  # append to whatever the environment already injects (e.g. safe.directory)
  local n="${GIT_CONFIG_COUNT:-0}" mode
  # AB#1037: apply is a rollout; the clone's hooks wiring is --check-workspace
  for mode in "--check-workspace" "--no-mcp --release $REL"; do
    run env "GIT_CONFIG_COUNT=$((n + 1))" "GIT_CONFIG_KEY_$n=core.hooksPath" \
      "GIT_CONFIG_VALUE_$n=$SCRATCH_REPO/scripts/git-hooks" \
      bash "$SCRATCH_REPO/scripts/install.sh" $mode
    echo "$mode (GIT_CONFIG_COUNT):"; echo "$output"
    [ "$status" -ne 0 ]
    [[ "$output" == *"supplied by this run's environment (scope 'command'"* ]]
    [[ "$output" != *"the same directory as scripts/git-hooks"* ]]
    [[ "$output" != *"→   git config --local core.hooksPath"* ]]
  done
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$status" -ne 0 ]
  [ -x "$SCRATCH_REPO/.git/hooks/pre-push" ]

  # a redirected global config is the environment too
  local alt="$SCRATCH_PARENT/alt.gitconfig"
  printf '[core]\n\thooksPath = %s\n' "$SCRATCH_REPO/scripts/git-hooks" >"$alt"
  run env "GIT_CONFIG_GLOBAL=$alt" bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply (GIT_CONFIG_GLOBAL):"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"supplied by this run's environment (scope 'global'"* ]]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$status" -ne 0 ]
}

@test "AB#706: a write git refuses (multi-valued core.hooksPath) is a FAIL with the summary, not a set -e abort" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  local empty="$SCRATCH_PARENT/empty-hooks"
  mkdir -p "$empty"
  git -C "$SCRATCH_REPO" config --local --add core.hooksPath "$empty"
  run git -C "$SCRATCH_REPO" config --local --get-all core.hooksPath
  [ "${#lines[@]}" -eq 2 ]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"FAIL: could not write core.hooksPath=scripts/git-hooks to .git/config (git config exited 5"*"resolve by hand"* ]]
  [[ "$output" == *"install FAILED"* ]]
  run git -C "$SCRATCH_REPO" config --local --get-all core.hooksPath
  [ "${#lines[@]}" -eq 2 ]
}

@test "AB#706: no hooksPath in .git/config, an include.path supplying a foreign dir with real hooks — refused, nothing written" {
  make_scratch_repo
  bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL" >/dev/null
  git -C "$SCRATCH_REPO" config --local --unset core.hooksPath
  local d="$SCRATCH_PARENT/team-hooks" cfg="$SCRATCH_PARENT/team.cfg"
  plant_hook "$d/pre-commit"
  plant_hook "$d/pre-push"
  printf '[core]\n\thooksPath = %s\n' "$d" >"$cfg"
  git -C "$SCRATCH_REPO" config --local include.path "$cfg"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  echo "--check:"; echo "$output"
  [ "$status" -ne 0 ]
  # the advice matches what apply does: resolve by hand, not "run install.sh"
  [[ "$output" == *"FAIL: core.hooksPath is '$d' (from file:$cfg) (expected scripts/git-hooks)"*"so resolve by hand"* ]]
  [[ "$output" != *"FAIL: core.hooksPath"*"run 'bash scripts/install.sh'"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  echo "apply:"; echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"already holds a real hook"*"resolve by hand"* ]]
  run git -C "$SCRATCH_REPO" config --local --get core.hooksPath
  [ "$status" -ne 0 ]
  [ -x "$d/pre-push" ]
}

# ── AB#1037 R2/SR-7: the installer suites are hermetic ──────────────────────
# Every installer suite's setup() calls fixture_installer_env, so a store or a
# source variable exported by whoever runs the tests never reaches a fixture
# rollout. Without it, an exported CLAUDE_HARNESS_STORE had the fixtures roll
# their releases into THAT store and flip its `current`.
@test "AB#1037 (R2/SR-7): an exported release store is never touched by a fixture rollout" {
  local outer="$FAKE_HOME/outer-store"
  mkdir -p "$outer"
  export CLAUDE_HARNESS_STORE="$outer" HARNESS_SOURCE="$WS" CLAUDE_HARNESS_SOURCE="$WS"
  fixture_installer_env
  [ -z "${HARNESS_SOURCE+set}" ]
  [ -z "${CLAUDE_HARNESS_SOURCE+set}" ]
  [ "$CLAUDE_HARNESS_STORE" = "$HOME/.claude-harness" ]
  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  [ -z "$(ls -A "$outer")" ]
  [ "$(readlink "$HOME/.claude-harness/current")" = "releases/$REL" ]
}

@test "AB#1037 (R2/SR-7): fixture_installer_env refuses to pin a store under the real home" {
  local real
  real="$(perl -e 'print((getpwuid($<))[7])')"
  run env HOME="$real" bash -c "source '${BATS_TEST_DIRNAME}/../lib/fixture-repo.bash'; fixture_installer_env"
  [ "$status" -ne 0 ]
  [[ "$output" == *"HOME is not a fake home"* ]]
  # nor when perl, which it once asked, is not on PATH (AB#1056, R27)
  mkdir -p "$FAKE_HOME/only-id"
  ln -s "$(command -v id)" "$FAKE_HOME/only-id/id"
  run env HOME="$real" PATH="$FAKE_HOME/only-id" "$BASH" -c "source '${BATS_TEST_DIRNAME}/../lib/fixture-repo.bash'; fixture_installer_env"
  [ "$status" -ne 0 ]
  [[ "$output" == *"HOME is not a fake home"* ]]
}

# ── AB#1037: the first rollout migrates first-party skill links off a clone ──
# The layout before releases linked ~/.claude/skills/<name> straight into a
# clone. The rollout's preflight writes nothing, so it must judge such a link
# as the projected link the apply pass replaces it with — not as an external
# skill, which at the top rung refused every first rollout on a machine that
# had installed from a clone (the gate-hooks R11 fixture's failure). A link
# under a name the release does not have is still an unlisted external skill,
# refused with its FAIL line before anything changes.
@test "AB#1037: a first-party skill linked into a clone is migrated by the rollout at the top rung; any other link is still refused" {
  [ "$(jq -r '.governance' "$WS/.claude/gate.json")" = regulated ]   # the top rung
  mkdir -p "$FAKE_HOME/.claude/skills"
  ln -s "$WS/home/skills/drain" "$FAKE_HOME/.claude/skills/drain"
  ln -s "$WS/home/skills/drain" "$FAKE_HOME/.claude/skills/not-a-release-skill"

  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -ne 0 ]
  grep -qF "FAIL: $FAKE_HOME/.claude/skills/not-a-release-skill is an external skill that scripts/skills-allowlist.json does not name" <<<"$output"
  [[ "$output" != *"skills/drain is an external skill"* ]]
  grep -qF "rollout of $REL refused — the release in effect is unchanged (none)" <<<"$output"
  [ ! -e "$FAKE_HOME/.claude-harness/current" ]
  [ ! -L "$FAKE_HOME/.claude-harness/current" ]
  [ "$(readlink "$FAKE_HOME/.claude/skills/drain")" = "$WS/home/skills/drain" ]

  rm "$FAKE_HOME/.claude/skills/not-a-release-skill"
  run bash "$WS/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(cd -P "$FAKE_HOME/.claude/skills/drain" && pwd)" = "$(cd -P "$FAKE_HOME/.claude-harness/releases/$REL/home/skills/drain" && pwd)" ]
  [[ "$(readlink "$FAKE_HOME/.claude/skills/drain")" == */.claude-harness/current/home/skills/drain ]]
  run bash "$WS/scripts/install.sh" --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}
