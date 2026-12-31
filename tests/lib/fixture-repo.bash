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

# fixture_repo_quiet REPO — stop git from starting background maintenance in
# REPO (a work tree or a bare repository), by that repository's own config
# (AB#1156).
#
# commit, fetch and receive-pack end by starting `git maintenance run --auto
# --detach`, which works under objects/maintenance.lock. A local clone that
# copies objects/ while that file goes away fails. maintenance.auto=false stops
# the start. receive.autogc=false also stops receive-pack's, and gc.auto=0 is for
# a git that runs `gc --auto` instead. A clone does not copy its source's local
# config, so each repository that is committed in, fetched in or pushed to and
# then cloned needs its own.
# DEFERRED: AB#1179 — R-1, R-4
fixture_repo_quiet() {
  local gitdir="$1"
  [ ! -d "$gitdir/.git" ] || gitdir="$gitdir/.git"
  # `git config` alone would write a `config` file into any directory.
  if [ ! -f "$gitdir/HEAD" ]; then
    echo "fixture_repo_quiet: '$1' is not a git repository" >&2
    return 1
  fi
  git --git-dir="$gitdir" config maintenance.auto false &&
    git --git-dir="$gitdir" config gc.auto 0 &&
    git --git-dir="$gitdir" config receive.autogc false
}

# fixture_bare_clone SRC DEST [GIT-COMMAND ...] — the bare origin of a fixture:
# a bare clone of SRC at DEST, then fixture_repo_quiet DEST. GIT-COMMAND
# (default: git) runs the clone, so a suite's isolating wrapper stays in effect
# (fx_git, or "${fxg[@]}"). tests/harness/fixture-repo.bats fails on a bare
# clone made anywhere else under tests/ that it does not list.
fixture_bare_clone() {
  local src="$1" dest="$2"
  shift 2
  [ "$#" -gt 0 ] || set -- git
  "$@" clone -q --bare "$src" "$dest" || return 1
  fixture_repo_quiet "$dest"
}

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
  git clone -q --no-hardlinks "$repo_root" "$template_dir" || return 1
  # Every copy of the template inherits this (AB#1156).
  fixture_repo_quiet "$template_dir" || return 1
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
# scripts/install.sh is here because the validator sources it for its predicates,
# and home/hooks/lib.sh because install.sh sources that.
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
    "home/hooks/lib.sh" "home/hooks/gate-forge-landing.sh" "tests/harness/gate-forge-landing.bats" \
    "README.md" "scripts/install.sh" "tests/requirements/req-1030.bats" \
    "tests/requirements/req-1032.bats" \
    "$@" || return 1
  # The hook must arrive EXECUTABLE: validate-config.sh fails a shipped hook
  # that is not, and a copy that silently dropped the bit would turn the
  # fixture red for a reason no test is about.
  chmod +x "$template_dir/home/hooks/gate-forge-landing.sh"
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
  local real_home='' user
  unset CLAUDE_HARNESS_STORE HARNESS_SOURCE CLAUDE_HARNESS_SOURCE
  # The account's home from the password database, not from $HOME: bash's own
  # ~<name>, so no tool that may be missing decides it (R27). The name is
  # checked before eval reads it, and one that yields no home is a refusal.
  user="$(id -un 2>/dev/null)" || user=''
  case "$user" in
    ''|*[!A-Za-z0-9._-]*) ;;
    *) eval "real_home=~$user" ;;
  esac
  real_home="$(cd "$real_home" 2>/dev/null && [ -n "$real_home" ] && pwd -P)" || real_home=''
  if [ -z "$real_home" ]; then
    echo "fixture_installer_env: cannot tell which home is the real one (user '${user:-unknown}') — not running installer tests that could reach it" >&2
    return 1
  fi
  if [ -z "${HOME:-}" ] || [ "$(cd "$HOME" 2>/dev/null && pwd -P)" = "$real_home" ]; then
    echo "fixture_installer_env: HOME is not a fake home (${HOME:-unset}) — export a throwaway HOME first" >&2
    return 1
  fi
  export CLAUDE_HARNESS_STORE="$HOME/.claude-harness"
}

# fixture_pin_origin STORE URL — pin URL as the origin of every release in the
# store STORE (AB#1072), making the store when it is not there. It stands in for
# the Operator's confirmed `install.sh --set-origin URL`, which needs a terminal:
# a rollout is refused without the pin. The file is what --set-origin writes: one
# line, mode 0444. A test of a machine with no store removes it again.
fixture_pin_origin() {
  local store="$1" url="$2"
  if [ ! -d "$store" ]; then
    mkdir -p "${store%/*}" && mkdir -m 755 "$store" || return 1
  fi
  rm -f "$store/origin"
  printf '%s\n' "$url" >"$store/origin" && chmod 444 "$store/origin"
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
