#!/usr/bin/env bats
# @verifies AB-539
#
# AB#539: Claude Code treats a non-2 hook exit as non-blocking, so a wired
# hook whose command does not resolve to an executable (wrong path, chmod -x,
# or a "$HOME/..." path install.sh absolutized against a HOME that has since
# moved) fails OPEN and SILENTLY. session-context.sh asserts, at every
# session start, that each hook command wired in the live settings.json
# resolves to an executable in the real environment, and prints a LOUD
# advisory naming any that do not.
#
# This file is self-contained (its own fixtures, no shared helpers) so it can
# be run in isolation: bats tests/harness/session-context-hook-wiring.bats

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
HOOK="${REPO_ROOT}/home/hooks/session-context.sh"

setup() {
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/session-context-hook-wiring-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  mkdir -p "$FAKE_HOME/.claude/hooks"

  R="$(mktemp -d "${TMPDIR:-/tmp}/session-context-hook-wiring.XXXXXX")"; R="$(cd -P "$R" && pwd)"
  git init -q "$R"
  git -C "$R" config user.email tester@example.com
  git -C "$R" config user.name Tester
  git -C "$R" config commit.gpgsign false
  printf 'x\n' >"$R/readme.md"
  git -C "$R" add readme.md
  git -C "$R" commit -q -m fixture

  # A hook that genuinely resolves: a real, executable, on-disk script.
  OK_HOOK="$FAKE_HOME/.claude/hooks/ok.sh"
  printf '#!/bin/sh\nexit 0\n' >"$OK_HOOK"
  chmod +x "$OK_HOOK"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${R:-}" ] && rm -rf "$R"
  true
}

session() {  # session <cwd>
  printf '{"cwd":"%s","source":"startup"}' "$1" | "$HOOK" "$1"
}

write_settings() {  # write_settings <json-array-of-command-strings>
  jq -n --argjson cmds "$1" \
    '{hooks:{SessionStart:[{hooks:($cmds | map({type:"command", command:.}))}]}}' \
    >"$FAKE_HOME/.claude/settings.json"
}

@test "all wired hooks resolve: no HOOK WIRING BROKEN advisory" {
  write_settings "$(jq -n --arg ok "$OK_HOOK" '[$ok]')"

  run session "$R"
  [ "$status" -eq 0 ]
  run grep -cF "HOOK WIRING BROKEN" <<<"$output"
  [ "$status" -ne 0 ]
}

@test "a non-existent wired hook command fires a loud advisory naming it" {
  ghost="$FAKE_HOME/.claude/hooks/ghost.sh"
  write_settings "$(jq -n --arg ok "$OK_HOOK" --arg ghost "$ghost" '[$ok, $ghost]')"

  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "HOOK WIRING BROKEN" <<<"$output"
  grep -qF "$ghost" <<<"$output"
  # the resolvable one is not misreported as broken
  run grep -cF "-> $OK_HOOK" <<<"$output"
  [ "$status" -ne 0 ]
}

@test "a wired hook file that exists but is not executable fires the advisory" {
  not_exec="$FAKE_HOME/.claude/hooks/not-exec.sh"
  printf '#!/bin/sh\nexit 0\n' >"$not_exec"
  chmod -x "$not_exec"
  write_settings "$(jq -n --arg ne "$not_exec" '[$ne]')"

  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "HOOK WIRING BROKEN" <<<"$output"
  grep -qF "$not_exec" <<<"$output"
}

@test "a stale absolutized path from a HOME that has since moved is named, not re-expanded" {
  # install.sh absolutizes "$HOME/..." at render time. If HOME later moves
  # (a fresh machine, a rehomed account) the RECORDED path is what it was at
  # install time — a concrete absolute path under the OLD home — and it must
  # be tested exactly as recorded, never re-expanded against the current
  # $HOME (that would silently launder the exact failure this exists to
  # catch).
  stale="/Users/some-retired-home-that-does-not-exist/.claude/hooks/session-context.sh"
  write_settings "$(jq -n --arg ok "$OK_HOOK" --arg stale "$stale" '[$ok, $stale]')"

  run session "$R"
  [ "$status" -eq 0 ]
  grep -qF "HOOK WIRING BROKEN" <<<"$output"
  grep -qF "$stale" <<<"$output"
}

@test "the literal, un-rendered \$HOME/... spelling is expanded against the real HOME before testing" {
  # home/settings.base.json keeps the literal "$HOME/..." spelling on
  # purpose (see render_settings in scripts/install.sh); a defensive reader
  # of that spelling must expand it against the CURRENT $HOME, not treat the
  # literal dollar-sign path as a file that can never exist.
  write_settings '["$HOME/.claude/hooks/ok.sh"]'

  run session "$R"
  [ "$status" -eq 0 ]
  run grep -cF "HOOK WIRING BROKEN" <<<"$output"
  [ "$status" -ne 0 ]
}

@test "no settings.json present: the check is skipped, not an error" {
  rm -f "$FAKE_HOME/.claude/settings.json"

  run session "$R"
  [ "$status" -eq 0 ]
  run grep -cF "HOOK WIRING BROKEN" <<<"$output"
  [ "$status" -ne 0 ]
}
