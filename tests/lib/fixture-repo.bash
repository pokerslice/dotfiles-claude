#!/usr/bin/env bash
# tests/lib/fixture-repo.bash — AB#540
#
# Shared per-file fixture-repo templating. Several *.bats files clone this
# repo (git clone -q --no-hardlinks "$REPO_ROOT" ...) as a throwaway sandbox
# for install.sh, once per TEST, so install.sh never mutates the real
# checkout. The clone itself — walking and copying the whole object store —
# is the expensive, and entirely repeatable, part of that setup: its result
# is identical for every test in the file (same REPO_ROOT commit + the same
# working-tree overlay files copied on top). This helper builds that clone
# ONCE per file (in setup_file, under BATS_FILE_TMPDIR) and gives each test a
# cheap copy-on-write duplicate instead of repeating the clone.
#
# Usage, from a *.bats file's setup_file()/setup():
#   load '../lib/fixture-repo'
#   setup_file() { fixture_repo_build_template "$REPO_ROOT" "$BATS_FILE_TMPDIR/template" "scripts/install.sh"; }
#   setup()      {
#     local parent; parent="$(mktemp -d "${TMPDIR:-/tmp}/fixture.XXXXXX")"
#     SCRATCH_REPO="$parent/repo"   # never independently created/removed — no
#                                   # mktemp-then-rmdir TOCTOU window for
#                                   # something else to occupy the name first
#     fixture_repo_copy "$BATS_FILE_TMPDIR/template" "$SCRATCH_REPO"
#   }
#
# Tests that mutate the fixture (git config, file writes, moves) each get
# their own copy — that mutation is the point of the test — but sourcing all
# of them from one already-built template avoids paying the clone's fixed
# cost (git init + object walk) more than once per file.

# fixture_repo_build_template REPO_ROOT TEMPLATE_DIR [REL_PATH ...]
#
# Clones REPO_ROOT into TEMPLATE_DIR (which must not already exist) and lays
# each given working-tree REL_PATH on top, so a fix-in-progress in those
# files/dirs reads as green and a regression reads as red — exactly like the
# git-clone-plus-overlay call sites this replaces. Pass every overlay path
# the caller's original per-test clone used to copy (e.g. "scripts/install.sh",
# ".claude/gate.json") — there is no implicit default.
fixture_repo_build_template() {
  local repo_root="$1" template_dir="$2"
  shift 2
  git clone -q --no-hardlinks "$repo_root" "$template_dir"
  local rel
  for rel in "$@"; do
    mkdir -p "$(dirname "$template_dir/$rel")"
    cp -R "$repo_root/$rel" "$template_dir/$rel"
  done
}

# fixture_installer_env — make the CURRENT test's environment hermetic for
# scripts/install.sh (AB#1037). Call it from every installer suite's setup(),
# AFTER `export HOME=<fake home>`.
#
# The installer reads its release store from CLAUDE_HARNESS_STORE (default
# $HOME/.claude-harness) and refuses HARNESS_SOURCE / CLAUDE_HARNESS_SOURCE.
# A developer or CI job that exports any of them would otherwise reach every
# fixture rollout: an exported store means the tests roll their fixture
# releases into THAT store (the real one, on a developer's machine), and an
# exported source variable turns every rollout into a refusal. So all three
# are unset, and the store is pinned explicitly under the fake HOME.
#
# Fails (non-zero, with the reason) when HOME is still the real home of the
# user running the tests: that is a setup() that forgot to fake it, and the
# store pinned under it would be the real one.
fixture_installer_env() {
  local real_home
  unset CLAUDE_HARNESS_STORE HARNESS_SOURCE CLAUDE_HARNESS_SOURCE
  # The account's home from the password database, not from $HOME.
  # DEFERRED: AB#1056 (R27)
  real_home="$(perl -e 'print((getpwuid($<))[7])' 2>/dev/null)" || real_home=''
  [ -z "$real_home" ] || real_home="$(cd "$real_home" 2>/dev/null && pwd -P)" || real_home=''
  if [ -z "${HOME:-}" ] || { [ -n "$real_home" ] && [ "$(cd "$HOME" 2>/dev/null && pwd -P)" = "$real_home" ]; }; then
    echo "fixture_installer_env: HOME is not a fake home (${HOME:-unset}) — export a throwaway HOME first" >&2
    return 1
  fi
  export CLAUDE_HARNESS_STORE="$HOME/.claude-harness"
}

# fixture_rm_rf PATH... — remove fixture trees that may hold a release store.
# install.sh seals every directory of a release read-only (AB#1037, SR-20), so
# a plain `rm -rf` of a fake HOME that a rollout wrote into fails; each tree is
# made writable first. A symlink operand is removed, never followed.
fixture_rm_rf() {
  local p
  for p in "$@"; do
    [ -n "$p" ] || continue
    if [ -L "$p" ]; then rm -f "$p"; continue; fi
    [ -e "$p" ] || continue
    chmod -R u+w "$p" 2>/dev/null || true
    rm -rf "$p"
  done
}

# fixture_repo_copy TEMPLATE_DIR DEST_DIR
#
# DEST_DIR must not already exist (its parent must, and must not be shared
# with anything concurrent — see the mktemp-child-dir usage note above).
# Prefers a copy-on-write duplicate — APFS clonefile (macOS `cp -c`) or a
# filesystem-level reflink (`cp --reflink=auto`, Linux btrfs/xfs) — and falls
# back to a plain recursive copy everywhere else. Either way the result is a
# fully independent directory: mutating it (git config, file writes) never
# touches the template. Each attempt is torn down before the next: a `cp -c`
# that fails partway still creates DEST_DIR, and `cp -R` into an
# already-existing directory nests the source one level deeper
# (DEST_DIR/basename(TEMPLATE_DIR)) instead of populating it — leaving that
# behind would make the failure invisible instead of loud.
fixture_repo_copy() {
  local template_dir="$1" dest_dir="$2"
  rm -rf "$dest_dir"
  if cp -c -R "$template_dir" "$dest_dir" 2>/dev/null; then
    return 0
  fi
  rm -rf "$dest_dir"
  if cp --reflink=auto -a "$template_dir" "$dest_dir" 2>/dev/null; then
    return 0
  fi
  rm -rf "$dest_dir"
  cp -a "$template_dir" "$dest_dir"
}
