#!/usr/bin/env bats
# @verifies REQ-475
# REQ-475 — "The version-controlled tree contains only source"
#
# scripts/install.sh's de-symlink migration is the one-time step that turns a
# repo whose working tree WAS ~/.claude (git-ignored runtime state living
# inside a tracked checkout) into a real ~/.claude with the repo left holding
# only source. These tests run the installer against a throwaway clone of
# this repo (never the live checkout) so runtime fixtures — telemetry/,
# projects/, history.jsonl, secrets.env — can be fabricated and inspected
# without touching anything real.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
load '../lib/fixture-repo'

# AB#540: the clone (walking/copying this repo's whole object store) is
# identical for every test in this file — same REPO_ROOT commit, same
# scripts/install.sh overlay — so it is built ONCE here rather than
# per-test. git clone copies COMMITTED state, so the install.sh overlay
# below still applies: without it the suite would silently exercise HEAD's
# installer rather than the one being edited — a fix in the working tree
# would read as red (and a regression as green) until it was committed.
# Test what's on disk now.
# AB#1037: the harness in effect is a published RELEASE (REQ-1029), so every
# rollout here is `install.sh --release $REL` from the throwaway clone, whose
# bare origin carries the tag. The release is cut in the template, BEFORE any
# test fabricates runtime fixtures in a scratch copy, so those stay untracked.
REL=v9.9.9
fx_git() {
  git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c tag.gpgsign=false \
      -c user.name=fixture -c user.email=fixture@example.invalid "$@"
}
setup_file() {
  fixture_repo_build_template "$REPO_ROOT" "${BATS_FILE_TMPDIR}/template" \
    "scripts/install.sh" "home/hooks/lib.sh"
  fx_git -C "${BATS_FILE_TMPDIR}/template" checkout -q -B main
  fx_git -C "${BATS_FILE_TMPDIR}/template" add -A
  fx_git -C "${BATS_FILE_TMPDIR}/template" commit -q --allow-empty -m "fixture release"
  fx_git -C "${BATS_FILE_TMPDIR}/template" tag "$REL"
}

setup() {
  # Canonicalised (cd -P) so REPO_DIR's plain `pwd` inside install.sh and the
  # `cd -P`-resolved symlink target agree byte-for-byte on this box: mktemp
  # hands back a path under TMPDIR (or /tmp), and on macOS both /var/folders/...
  # and /tmp sit behind a symlink to /private/..., so an un-canonicalised path
  # here would make the de-symlink migration's own foreign-symlink guard
  # misfire on a symlink that is in fact pointing at the repo. See the defect
  # note in the completion report.
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/req-475-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  fixture_installer_env
  # AB#540/L1: fresh child name under a just-created mktemp dir, not
  # `mktemp -d` + `rmdir` — the latter has a TOCTOU window between removing
  # the directory and fixture_repo_copy recreating it.
  SCRATCH_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/req-475-scratch-parent.XXXXXX")"; SCRATCH_PARENT="$(cd -P "$SCRATCH_PARENT" && pwd)"
  SCRATCH_REPO="$SCRATCH_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$SCRATCH_REPO"
  fixture_bare_clone "${BATS_FILE_TMPDIR}/template" "$SCRATCH_PARENT/origin.git" fx_git
  fx_git -C "$SCRATCH_REPO" remote set-url origin "$SCRATCH_PARENT/origin.git"
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$SCRATCH_PARENT/origin.git"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && fixture_rm_rf "$FAKE_HOME"
  [ -n "${SCRATCH_PARENT:-}" ] && rm -rf "$SCRATCH_PARENT"
}

# Fabricate the runtime fixtures a pre-Phase-1 checkout would have accumulated:
# ignored entries (telemetry/, projects/, history.jsonl, secrets.env @ 0600),
# a plain untracked file the installer has no business touching, and confirm
# a tracked file is present to prove it's never a migration candidate.
seed_pre_phase1_fixtures() {
  mkdir -p "$SCRATCH_REPO/telemetry" "$SCRATCH_REPO/projects/sub"
  printf 'telemetry-payload\n' >"$SCRATCH_REPO/telemetry/foo.txt"
  printf 'project-state\n' >"$SCRATCH_REPO/projects/sub/x.txt"
  printf 'history-line\n' >"$SCRATCH_REPO/history.jsonl"
  printf 'SECRET=shh\n' >"$SCRATCH_REPO/secrets.env"
  chmod 600 "$SCRATCH_REPO/secrets.env"
  printf 'not gitignored, not committed either\n' >"$SCRATCH_REPO/adhoc-untracked.txt"
  ln -s "$SCRATCH_REPO" "$FAKE_HOME/.claude"
}

@test "REQ-475: de-symlink migration moves every git-ignored runtime entry byte-identical into the real ~/.claude" {
  seed_pre_phase1_fixtures
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  [ -d "$FAKE_HOME/.claude" ]
  [ ! -L "$FAKE_HOME/.claude" ]

  [ "$(cat "$FAKE_HOME/.claude/telemetry/foo.txt")" = "telemetry-payload" ]
  [ "$(cat "$FAKE_HOME/.claude/projects/sub/x.txt")" = "project-state" ]
  [ "$(cat "$FAKE_HOME/.claude/history.jsonl")" = "history-line" ]
  [ "$(cat "$FAKE_HOME/.claude/secrets.env")" = "SECRET=shh" ]
}

@test "REQ-475: de-symlink migration leaves zero git-ignored entries inside the repo tree afterward" {
  seed_pre_phase1_fixtures
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  [ ! -e "$SCRATCH_REPO/telemetry" ]
  [ ! -e "$SCRATCH_REPO/projects" ]
  [ ! -e "$SCRATCH_REPO/history.jsonl" ]
  [ ! -e "$SCRATCH_REPO/secrets.env" ]

  run git -C "$SCRATCH_REPO" status --porcelain=v1 --ignored=matching --untracked-files=normal
  [ "$status" -eq 0 ]
  entries="$output"
  run grep -qE '^!! ' <<<"$entries"
  [ "$status" -ne 0 ]
}

@test "REQ-475: de-symlink migration warns on a plain-untracked entry and does not move it" {
  seed_pre_phase1_fixtures
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  grep -qF "untracked 'adhoc-untracked.txt'" <<<"$output"
  # still exactly where it was — never moved into the runtime tree
  [ -f "$SCRATCH_REPO/adhoc-untracked.txt" ]
  [ ! -e "$FAKE_HOME/.claude/adhoc-untracked.txt" ]
}

@test "REQ-475: de-symlink migration never moves a tracked file" {
  seed_pre_phase1_fixtures
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  # README.md is tracked and must stay exactly where git put it.
  [ -f "$SCRATCH_REPO/README.md" ]
  [ ! -e "$FAKE_HOME/.claude/README.md" ]
}

@test "REQ-475: --check fails when a git-ignored runtime entry is present in the repo root" {
  # Regression guard for a vacuous check: this probe used to run
  #   git status --porcelain=v1 --ignored=matching --untracked-files=no
  # which git rejects ("Unsupported combination of ignored and untracked-files
  # arguments", exit 128, no output). The 2>/dev/null || true around it
  # swallowed the fatal, so the loop saw zero lines and --check unconditionally
  # reported "ok: no runtime (git-ignored) entries inside the repo tree" no
  # matter what was in the tree. Prove the FAIL can actually fire.

  # A normal (non-symlink-migration) install, then a runtime entry reappears
  # inside the source tree — e.g. Claude Code ran with cwd set to the repo.
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  # Clean tree first: --check must pass before the leak is introduced, so a
  # failure below is attributable to the leak and not to ambient state.
  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  [ "$status" -eq 0 ]
  grep -qF "ok:   no runtime (git-ignored) entries inside the repo tree" <<<"$output"

  mkdir -p "$SCRATCH_REPO/telemetry"
  printf 'oops\n' >"$SCRATCH_REPO/telemetry/leak.txt"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  [ "$status" -ne 0 ]
  grep -qF "FAIL: runtime entries still inside the repo tree" <<<"$output"
  grep -qF "telemetry" <<<"$output"
}

@test "REQ-475: --check does not fail on a plain-untracked (non-ignored) file" {
  # The probe must filter to '!!' entries. --untracked-files=normal also emits
  # '??' lines; counting those would make --check fail on any ordinary
  # work-in-progress file, which is the user's business, not runtime leakage.
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  printf 'not gitignored, not committed either\n' >"$SCRATCH_REPO/adhoc-untracked.txt"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  [ "$status" -eq 0 ]
  grep -qF "ok:   no runtime (git-ignored) entries inside the repo tree" <<<"$output"
}

@test "REQ-475: migration moves runtime entries whose names contain tabs, spaces and quotes" {
  # git quotes/escapes such paths in its default (non -z) porcelain output, so a
  # newline/tab/quote/non-ASCII name parsed from that output no longer matches
  # the file on disk: the entry was silently skipped and the runtime file stayed
  # in the repo while install.sh reported success. NUL-delimited output fixes it.
  mkdir -p "$SCRATCH_REPO/telemetry"
  printf 'tabbed\n'   >"$SCRATCH_REPO/telemetry/$(printf 'tab\tname').log"
  printf 'spaced\n'   >"$SCRATCH_REPO/telemetry/two words.log"
  printf 'quoted\n'   >"$SCRATCH_REPO/telemetry/quote\"name.log"
  printf 'accented\n' >"$SCRATCH_REPO/telemetry/café.log"
  ln -s "$SCRATCH_REPO" "$FAKE_HOME/.claude"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  # every awkward name arrived intact…
  [ "$(cat "$FAKE_HOME/.claude/telemetry/$(printf 'tab\tname').log")" = "tabbed" ]
  [ "$(cat "$FAKE_HOME/.claude/telemetry/two words.log")" = "spaced" ]
  [ "$(cat "$FAKE_HOME/.claude/telemetry/quote\"name.log")" = "quoted" ]
  [ "$(cat "$FAKE_HOME/.claude/telemetry/café.log")" = "accented" ]

  # …and nothing was left behind in the source tree.
  [ ! -e "$SCRATCH_REPO/telemetry" ]
  run git -C "$SCRATCH_REPO" status --porcelain=v1 -z --ignored=matching --untracked-files=normal
  [ "$status" -eq 0 ]
  entries="$output"
  run grep -qa '!!' <<<"$entries"
  [ "$status" -ne 0 ]
}

@test "REQ-475: migration survives core.quotePath escaping of non-ASCII names" {
  # core.quotePath=true is the default and escapes non-ASCII in non -z output.
  git -C "$SCRATCH_REPO" config core.quotePath true
  mkdir -p "$SCRATCH_REPO/telemetry"
  printf 'accented\n' >"$SCRATCH_REPO/telemetry/café.log"
  ln -s "$SCRATCH_REPO" "$FAKE_HOME/.claude"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  [ "$(cat "$FAKE_HOME/.claude/telemetry/café.log")" = "accented" ]
  [ ! -e "$SCRATCH_REPO/telemetry" ]
}

# ---------------------------------------------------------------------------
# Project-local .claude/ (AB#521): the repo root's own .claude/ directory
# (settings.local.json etc.) is project-scope config, not runtime state. It
# must be left in the repo tree — not migrated, not flagged by --check —
# while genuine git-ignored runtime entries elsewhere still migrate/fail as
# before.
# ---------------------------------------------------------------------------

@test "REQ-475: de-symlink migration leaves a project-local .claude/ in the repo tree" {
  mkdir -p "$SCRATCH_REPO/.claude" "$SCRATCH_REPO/telemetry"
  printf '{"foo":"bar"}\n' >"$SCRATCH_REPO/.claude/settings.local.json"
  printf 'telemetry-payload\n' >"$SCRATCH_REPO/telemetry/foo.txt"
  ln -s "$SCRATCH_REPO" "$FAKE_HOME/.claude"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  # project-local .claude/ stays in the repo, untouched — not swept into runtime
  [ -f "$SCRATCH_REPO/.claude/settings.local.json" ]
  [ "$(cat "$SCRATCH_REPO/.claude/settings.local.json")" = '{"foo":"bar"}' ]

  # a genuine runtime entry elsewhere still migrates as before
  [ "$(cat "$FAKE_HOME/.claude/telemetry/foo.txt")" = "telemetry-payload" ]
  [ ! -e "$SCRATCH_REPO/telemetry" ]
}

@test "REQ-475: --check passes with a project-local .claude/ directory present" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  mkdir -p "$SCRATCH_REPO/.claude"
  printf '{"foo":"bar"}\n' >"$SCRATCH_REPO/.claude/settings.local.json"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  [ "$status" -eq 0 ]
  grep -qF "ok:   no runtime (git-ignored) entries inside the repo tree" <<<"$output"
}

@test "REQ-475: --check still fails on a genuine runtime leak even with .claude/ present" {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]

  mkdir -p "$SCRATCH_REPO/.claude" "$SCRATCH_REPO/telemetry"
  printf '{"foo":"bar"}\n' >"$SCRATCH_REPO/.claude/settings.local.json"
  printf 'oops\n' >"$SCRATCH_REPO/telemetry/leak.txt"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check-workspace
  [ "$status" -ne 0 ]
  # Exact match on the FAIL line's straggler list: telemetry must be named and
  # .claude must not, distinguishing this from the .claude substring that
  # appears naturally in every other line of --check output (e.g. "$CLAUDE_DIR
  # is a real directory"), which a bare substring grep for '.claude' can't
  # tell apart.
  fail_line="$(grep -F 'FAIL: runtime entries still inside the repo tree' <<<"$output")"
  [ "$fail_line" = "FAIL: runtime entries still inside the repo tree: telemetry" ]
}
