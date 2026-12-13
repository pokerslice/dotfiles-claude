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

# fixture_repo_build_validate_template REPO_ROOT TEMPLATE_DIR [REL_PATH ...]
#
# fixture_repo_build_template for a fixture that runs a SANDBOXED COPY of
# scripts/validate-config.sh: the overlay below, plus any REL_PATH the caller
# adds. The ONE copy of that overlay (AB#962); req-481.bats and
# governance-profile.bats used to keep it by hand, twice.
#
# AB#639: the overlay is not a convenience — validate-config.sh CROSS-CHECKS
# these files against each other (the falsification manifest against the hooks
# on disk and their evidence files; the required-ask list against
# home/settings.base.json; settings.json against that base; the governance
# section against the resolver, the template and the doc). Overlay a
# working-tree validate-config.sh and manifest onto a clone carrying the
# COMMITTED hooks and settings and the fixture is internally inconsistent: a
# test asserting exit 0 then fails on findings that have nothing to do with
# what it mutates. Every file that participates in one of those cross-checks
# belongs here, which is why adding ONE hook means adding five paths: the hook,
# its manifest evidence file, the settings that wire it, the root settings
# mirror, and the README whose generated component inventory enumerates it.
fixture_repo_build_validate_template() {
  local repo_root="$1" template_dir="$2"
  shift 2
  fixture_repo_build_template "$repo_root" "$template_dir" \
    "scripts/validate-config.sh" ".claude/gate.json" \
    "tests/gate-falsification.manifest" "tests/gate-falsification.baseline" \
    "tests/harness/gate-hooks.bats" "tests/harness/gitleaks-precommit.bats" \
    "tests/harness/gate-hooks-req-479.bats" "tests/harness/gate-hooks-req-480.bats" \
    "tests/harness/gate-hooks-req-550.bats" "tests/harness/gate-hooks-req-710.bats" \
    "tests/harness/gate-hooks-req-710-timing.bats" "tests/harness/gate-hooks-req-711.bats" \
    "tests/harness/gate-hooks-req-871.bats" "tests/harness/gate-hooks-session-context.bats" \
    "tests/harness/port-conformance.bats" "tests/requirements/req-481.bats" \
    "scripts/governance-profile.sh" "templates/gate.json.example" \
    "docs/governance-profile.md" "tests/harness/governance-profile.bats" \
    "home/settings.base.json" "settings.json" "settings.example.json" \
    "home/hooks/gate-forge-landing.sh" "tests/harness/gate-forge-landing.bats" \
    "README.md" \
    "$@" || return 1
  # The hook must arrive EXECUTABLE: validate-config.sh fails a shipped hook
  # that is not, and a copy that silently dropped the bit would turn the
  # fixture red for a reason no test is about.
  chmod +x "$template_dir/home/hooks/gate-forge-landing.sh"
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
