#!/usr/bin/env bash
#
# check-spec-pass.sh — is this item's history the spec-pass shape, and nothing
# else?
#
# For an item that delivers requirement behaviour (REQ-995), the test-writer
# records failing expectations from the Requirement BEFORE the implementer is
# dispatched (home/skills/drain/SKILL.md § 2c). "Before" is a claim about git
# history, so it is checked against git history: the drain runs the HARNESS
# checkout's copy of this script after the spec pass, before the writer is
# dispatched (--pre-writer), and again in § 2f before the push. Any non-zero
# exit is a STOP for the item. Which spec-pass tests are red is NOT judged here:
# the drain runs the verify_command and the orchestrator reads its output.
#
# ---------------------------------------------------------------------------
# THE ONE ACCEPTED SHAPE (allowlist polarity)
# ---------------------------------------------------------------------------
# Accepted only when ALL of these hold; anything else is a violation (exit 3):
#
#   fork-point   the base is the item's fork point: the one merge base of the
#                upstream (`--upstream`) and the spec commit. A base that is
#                itself an item commit is refused, so earlier item commits
#                cannot hide below it. The drain passes the same sha as both
#                (SKILL.md § 2b: the commit the item's worktree was created
#                from, recorded before any dispatch), so there this rule adds
#                nothing to spec-first; it bites for a caller whose upstream is
#                the default branch's tip.
#   linear       base..head holds no merge commit, and base is an ancestor of
#                head. A merge makes "the first commit after the base"
#                ambiguous, so non-linear history is REFUSED, not guessed at.
#   spec-first   the spec commit's one and only parent is the base.
#   descends     the spec commit is head or an ancestor of it. With `linear`
#                and `spec-first` this is enough: base..head is then one chain
#                whose first commit is the spec commit, so every other commit
#                in it descends from the spec commit.
#   test-only    the spec commit changes at least one path, and every path it
#                changes is an ADDED or MODIFIED regular file (mode 100644 or
#                100755) under a test root, with no segment below the root that
#                starts with `.`. A deletion, a symlink, a submodule, a path
#                outside every root, and a dot-file (`.gitattributes`,
#                `.gitignore`, a hidden helper directory) are violations: a
#                dot-file configures how tools treat OTHER files — `-diff`
#                hides a test's content from a reviewer's `git diff` — and is
#                not an expectation.
#
# What else a test root holds is accepted but REPORTED, never silently: each
# path's `status` (`added` or `modified`) is in `.spec_files`, so the reviewer's
# brief can name a modified pre-existing file (a shared helper, a falsification
# ledger) for what it is.
#
# --pre-writer adds, for the run between the spec pass and the writer:
#   tip          the worktree's HEAD is `--head`, and `--head` is `--spec`: the
#                spec commit is the tip, so it was not picked by its message.
#   clean        the worktree holds nothing but the spec commit: no staged,
#                modified, deleted or untracked path, the work-item marker
#                (`?? .claude/wi-context.json`, change-flow.md § The work-item
#                marker) alone excepted. Judged against a FRESH index of the
#                spec commit in the private copy (below), with the copy's empty
#                config: so no assume-unchanged or skip-worktree bit, no
#                `info/exclude`, no repo or global excludes file and no filter
#                driver of the item's repository applies — only the spec
#                commit's own committed `.gitignore` files. An untracked
#                `.gitignore`, `.gitattributes` or `.gitmodules` anywhere in the
#                worktree, ignored or not, is itself a violation (it could hide
#                or reshape the rest). A file only the operator's global
#                excludes ignore (`.DS_Store`) is untracked here, so a
#                violation; the remedy is on stderr.
#
# ---------------------------------------------------------------------------
# WHERE THE VERDICT IS READ — a private, re-hashed copy (SR-1 / R1)
# ---------------------------------------------------------------------------
# A worktree writer can write everything git consults in the shared git dir:
# `refs/replace/*`, `info/grafts`, `objects/info/commit-graph*`, `shallow`,
# `objects/info/alternates`, a loose object file overwritten with other content
# under the same name, the repo and worktree config, the index. Every one of
# them can change what `git rev-list --parents`, `git diff-tree` or `git status`
# reports there. So no verdict query runs in the item's repository: the four
# commits and their history are FETCHED (`git fetch <worktree> <sha>…`,
# protocol v2) into a private bare repository under this run's temp dir, and
# every history and tree query runs there. A fetch re-hashes every object it
# receives and re-reads every parent from the commit objects themselves, and
# upload-pack does not apply replace refs, so in the private copy:
#   - replace refs, grafts, a commit-graph, a shallow file and alternates of the
#     item's repository cannot change a parent or a tree, and the copy has none
#     of its own. A graft or forged commit-graph can only omit objects, and the
#     fetch then fails its connectivity check: exit 65;
#   - an object whose content is not its name (a loose object file overwritten
#     under the same name) fails the fetch (exit 65);
#   - the copy's config is fresh, it has no worktree of its own, and
#     `diff-tree` also runs with `--ignore-submodules=none`.
# Every inherited `GIT_*` variable is unset first (an inherited `GIT_DIR`
# overrides `-C`); then GIT_CONFIG_NOSYSTEM=1 and GIT_CONFIG_GLOBAL=/dev/null
# (git 2.32 or later is required for the second; an older git is exit 65),
# XDG_CONFIG_HOME in an empty temp dir, GIT_NO_REPLACE_OBJECTS=1,
# GIT_GRAFT_FILE=/dev/null, GIT_ATTR_NOSYSTEM=1, GIT_LITERAL_PATHSPECS=1,
# GIT_NO_LAZY_FETCH=1 and core.commitGraph=false — belts, since the copy has
# none of these to read. (HOME is left alone: a fresh HOME costs Apple's git
# shim ~0.4 s per call.)
#
# RESIDUAL, stated honestly. These still touch the item's repository, and read
# its repo config: `rev-parse --show-toplevel` and, with --pre-writer,
# `rev-parse HEAD`, both run in the worktree; and the fetch's upload-pack runs in
# the item's repository. upload-pack is built to be safe in an untrusted
# repository (its one code-running setting, uploadpack.packObjectsHook, is
# honoured from system and global config only, both neutralised here). A
# partial-clone repository (`extensions.partialClone`) would fetch a missing
# object from its promisor remote, running that remote's configured transport;
# GIT_NO_LAZY_FETCH=1 refuses that on git 2.45 or later, and an older git does
# not know the variable. The `clean` rule reads the worktree's FILES (through
# the private copy, as above), and with `--ignore-submodules=none` a submodule's
# own status runs in that submodule's repository, with its config. Every other
# `git -C "$WS"` call the drain makes shares these hazards; they are not this
# script's to close.
# DEFERRED: AB#1015 harden this gate (round-3 security findings SR-40, SR-41, SR-42, SR-45, SR-46, SR-48; R43)
#
# Cost: one local fetch of the history reaching the four commits per run (about
# 1.5 s for this repository); --pre-writer adds a full status of the worktree
# against a fresh index (every tracked file is hashed once) and one listing of
# its untracked files, ignored ones included.
#
# What counts as a TEST PATH: a path under one of the test roots, read from the
# requirements manifest (`.claude/requirements.json`, its `test_roots`) AS IT IS
# AT THE BASE — never at the spec commit or head, so an item cannot widen its
# own allowlist. A base with no manifest, or a manifest without `test_roots`,
# uses the adoption checker's defaults: `tests`, `test`, `spec`. A root is
# accepted in exactly the shapes scripts/verify-requirement-adoption.sh accepts
# (`_adopt_collect_roots`, `_adopt_accept_root`), read the same way — one jq
# call per index, so a root holding a newline is one root, refused: 1 to 64
# entries; each non-empty printable ASCII (0x20-0x7e, checked in jq); not
# absolute; no `..` segment; not the repository itself and not `.claude` (a
# root may not contain the manifest); not equal to, inside, or around another
# root. `./tests`, `tests/` and `tests//x` are normalised (`.` and empty
# segments dropped) before they are compared. The adoption checker also
# requires a declared root to exist on disk; this check is lexical, because the
# spec commit may create the first file under a declared root. Any other
# manifest shape is exit 65: more than one top-level JSON value, a non-object,
# a duplicate top-level key, a `.claude` that is a symlink or submodule, a
# manifest that is a symlink, submodule or directory, or a manifest that cannot
# be read — "absent from the base tree" (no `.claude`, a `.claude` that is a
# file, or no manifest in it: the defaults) and "unreadable" (65) are told apart
# by `ls-tree`.
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
#   check-spec-pass.sh --base SHA --spec SHA --head SHA --upstream SHA
#                      [--worktree DIR] [--quiet] [--pre-writer]
#
#   --base / --spec / --head / --upstream
#                 each a FULL object name (40 or 64 lowercase hex, all four the
#                 same length) naming a commit the worktree's repository hands
#                 over. Abbreviations and ref names are refused: a ref moves,
#                 and the check must judge exactly the commits recorded.
#   --worktree DIR  the item's worktree, its top level (default: the current
#                 directory).
#   --pre-writer  the run between the spec pass and the writer (tip, clean).
#
# stdout: the finding, as JSON (`mode`, `base`, `spec`, `head`, `upstream`,
# `commits`, `test_roots`, `test_roots_source`, `spec_paths`, `spec_files`,
# `accepted`, `violations[]` with `rule` and `detail`). Paths in it are the
# test-writer's: data, framed by the caller before an agent reads them.
# stderr: the operator-facing summary, printable ASCII only (anything else in
# a path or a detail reads as `?`), each value cut at 200 characters.
#
# Exit codes:
#   0   accepted
#   3   VIOLATION — every violated rule is named on stderr and in `.violations`
#   64  usage error: a missing, unknown or malformed argument, mixed object
#       name lengths, or not bash
#   65  cannot determine (fail closed — never reported as "accepted"): jq or
#       git missing, not the top level of a git worktree, a commit the
#       repository does not hand over (or hands over corrupt), the base's
#       manifest unreadable or malformed, or a git query that failed

if [ -z "${BASH_VERSION:-}" ]; then
  echo "check-spec-pass.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi
if shopt -qo posix 2>/dev/null; then
  echo "check-spec-pass.sh requires bash, not POSIX mode (run it as 'bash check-spec-pass.sh')" >&2
  exit 64
fi

set -euo pipefail
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/../../home/hooks/jq-neutral.sh"
export LC_ALL=C

_sp_quiet=0
_sp_announce() {
  [ "$_sp_quiet" -eq 1 ] && return 0
  echo "  drain[spec-pass]: $*" >&2
  return 0
}
_sp_usage() {
  echo "usage: check-spec-pass.sh --base SHA --spec SHA --head SHA --upstream SHA [--worktree DIR] [--quiet] [--pre-writer]" >&2
  exit 64
}
_sp_stop() {
  echo "  drain[spec-pass]: CANNOT DETERMINE — $1" >&2
  echo "  drain[spec-pass]: this is NOT 'the spec pass is in order' — the item stops here" >&2
  exit 65
}
# A value reaches stderr as printable ASCII only — every other byte (control,
# C1, bidi, any non-ASCII) reads as `?` — and bounded; the JSON on stdout
# carries it exactly (jq --arg escapes it).
_sp_san() { printf '%s' "$1" | tr -c ' -~' '?' | cut -c1-200; }

_sp_base=""
_sp_spec=""
_sp_head=""
_sp_up=""
_sp_ws="."
_sp_pre=0

while [ "$#" -gt 0 ]; do
  case "$1" in
    --base) [ "$#" -ge 2 ] || _sp_usage; _sp_base="$2"; shift 2 ;;
    --spec) [ "$#" -ge 2 ] || _sp_usage; _sp_spec="$2"; shift 2 ;;
    --head) [ "$#" -ge 2 ] || _sp_usage; _sp_head="$2"; shift 2 ;;
    --upstream) [ "$#" -ge 2 ] || _sp_usage; _sp_up="$2"; shift 2 ;;
    --worktree) [ "$#" -ge 2 ] || _sp_usage; _sp_ws="$2"; shift 2 ;;
    --pre-writer) _sp_pre=1; shift ;;
    --quiet) _sp_quiet=1; shift ;;
    -h|--help) _sp_usage ;;
    *) echo "check-spec-pass.sh: unknown argument '$(_sp_san "$1")'" >&2; _sp_usage ;;
  esac
done

_sp_full_sha() {
  [[ $1 =~ ^[0-9a-f]{40}$ || $1 =~ ^[0-9a-f]{64}$ ]]
}
for _sp_pair in "base:$_sp_base" "spec:$_sp_spec" "head:$_sp_head" "upstream:$_sp_up"; do
  _sp_name="${_sp_pair%%:*}"
  _sp_val="${_sp_pair#*:}"
  [ -n "$_sp_val" ] || { echo "check-spec-pass.sh: --$_sp_name is required" >&2; _sp_usage; }
  _sp_full_sha "$_sp_val" \
    || { echo "check-spec-pass.sh: --$_sp_name is not a full lowercase-hex object name" >&2; _sp_usage; }
  [ "${#_sp_val}" -eq "${#_sp_base}" ] \
    || { echo "check-spec-pass.sh: --$_sp_name and --base are object names of different lengths" >&2; _sp_usage; }
done
[ -n "$_sp_ws" ] || _sp_usage
_sp_mode=history
[ "$_sp_pre" -eq 1 ] && _sp_mode=pre-writer

# --- the environment: nothing inherited steers git --------------------------------
for _sp_v in ${!GIT_@}; do
  unset "$_sp_v"
done

{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || _sp_stop "jq is required"
command -v git >/dev/null 2>&1 || _sp_stop "git is required"

# GIT_CONFIG_GLOBAL (git 2.32) is what keeps the global config out; an older git
# would read it, so it is refused rather than trusted.
_sp_gv="$(git version 2>/dev/null)" || _sp_gv=""
[[ $_sp_gv =~ ^git\ version\ ([0-9]+)\.([0-9]+) ]] || _sp_stop "the git version could not be read"
if [ "${BASH_REMATCH[1]}" -lt 2 ] || { [ "${BASH_REMATCH[1]}" -eq 2 ] && [ "${BASH_REMATCH[2]}" -lt 32 ]; }; then
  _sp_stop "git 2.32 or later is required (GIT_CONFIG_GLOBAL)"
fi

_sp_tmp="$(mktemp -d "${TMPDIR:-/tmp}/check-spec-pass.XXXXXX")" || _sp_stop "no temporary directory"
trap 'rm -rf -- "$_sp_tmp"' EXIT
export XDG_CONFIG_HOME="$_sp_tmp/xdg"
export GIT_CONFIG_NOSYSTEM=1 GIT_CONFIG_GLOBAL=/dev/null GIT_NO_REPLACE_OBJECTS=1 \
  GIT_GRAFT_FILE=/dev/null GIT_ATTR_NOSYSTEM=1 GIT_LITERAL_PATHSPECS=1 \
  GIT_TERMINAL_PROMPT=0 GIT_OPTIONAL_LOCKS=0 GIT_NO_LAZY_FETCH=1
: >"$_sp_tmp/violations"

_sp_violate() {
  jq -nc --arg rule "$1" --arg detail "$2" '{rule:$rule, detail:$detail}' >>"$_sp_tmp/violations" \
    || _sp_stop "a violation could not be recorded"
}

# --- the worktree: its top level, and (pre-writer) its tip -------------------------
[ -d "$_sp_ws" ] || _sp_stop "'$(_sp_san "$_sp_ws")' is not a directory"
_sp_ws_abs="$(cd -P -- "$_sp_ws" 2>/dev/null && pwd -P)" || _sp_stop "'$(_sp_san "$_sp_ws")' cannot be resolved"
W() { git -C "$_sp_ws_abs" -c core.fsmonitor=false -c core.untrackedCache=false "$@"; }
_sp_top="$(W rev-parse --show-toplevel 2>/dev/null)" || _sp_top=""
[ -n "$_sp_top" ] || _sp_stop "'$(_sp_san "$_sp_ws")' is not a git repository"
_sp_top="$(cd -P -- "$_sp_top" 2>/dev/null && pwd -P)" || _sp_top=""
[ "$_sp_top" = "$_sp_ws_abs" ] || _sp_stop "'$(_sp_san "$_sp_ws")' is not the top level of a git worktree"

if [ "$_sp_pre" -eq 1 ]; then
  _sp_tip="$(W rev-parse --verify --quiet HEAD 2>/dev/null)" || _sp_tip=""
  [ -n "$_sp_tip" ] || _sp_stop "the worktree has no HEAD"
  [ "$_sp_tip" = "$_sp_head" ] \
    || _sp_violate tip "the worktree's HEAD is $_sp_tip, not --head $_sp_head"
  [ "$_sp_head" = "$_sp_spec" ] \
    || _sp_violate tip "--head is not the spec commit: before the writer is dispatched, the spec commit is the tip"
fi

# --- the private, re-hashed copy -----------------------------------------------------
_sp_fmt=sha1
[ "${#_sp_base}" -eq 64 ] && _sp_fmt=sha256
_sp_priv="$_sp_tmp/copy.git"
git init -q --bare --template= --object-format="$_sp_fmt" "$_sp_priv" >/dev/null 2>&1 \
  || _sp_stop "the private copy could not be created"
P() {
  git -C "$_sp_priv" -c core.commitGraph=false -c fetch.writeCommitGraph=false -c gc.auto=0 \
    -c maintenance.auto=false -c protocol.version=2 "$@"
}
P fetch -q --no-tags --no-write-fetch-head --no-recurse-submodules --end-of-options \
  "$_sp_ws_abs" "$_sp_base" "$_sp_spec" "$_sp_head" "$_sp_up" >/dev/null 2>&1 \
  || _sp_stop "the commits could not be copied out of the worktree's repository (a commit no ref reaches, a graft or commit-graph hiding a parent, or an object that is not what its name says)"

# Each name must be a commit that peels to ITSELF in the copy: a tag or tree
# object name that happens to peel to a commit is not the commit the record
# names, and a want upload-pack did not honour is simply absent.
for _sp_pair in "base:$_sp_base" "spec:$_sp_spec" "head:$_sp_head" "upstream:$_sp_up"; do
  _sp_name="${_sp_pair%%:*}"
  _sp_val="${_sp_pair#*:}"
  _sp_got="$(P rev-parse --verify --quiet --end-of-options "${_sp_val}^{commit}" 2>/dev/null)" || _sp_got=""
  [ "$_sp_got" = "$_sp_val" ] || _sp_stop "--$_sp_name $_sp_val is not a commit in this repository"
done

# --- clean (pre-writer): the worktree against a fresh index of the spec commit -------
# DEFERRED: AB#1017 false stops, record lifecycle and test hygiene (round-3 findings R40-R42, R44-R49, SR-47, CC-40..CC-49)
_sp_marker=".claude/wi-context.json"
_sp_untracked=0
if [ "$_sp_pre" -eq 1 ]; then
  # The private copy's git dir, config and a fresh index; only the worktree's
  # files are the item's.
  Q() {
    GIT_INDEX_FILE="$_sp_tmp/index" git -C "$_sp_ws_abs" --git-dir="$_sp_priv" --work-tree="$_sp_ws_abs" \
      -c core.bare=false -c core.fsmonitor=false -c core.untrackedCache=false "$@"
  }
  P update-ref --no-deref HEAD "$_sp_spec" >/dev/null 2>&1 \
    || _sp_stop "the private copy's HEAD could not be set to the spec commit"
  Q read-tree --end-of-options "$_sp_spec" >/dev/null 2>&1 \
    || _sp_stop "a fresh index of the spec commit could not be built"
  Q status --porcelain=v1 -z --untracked-files=all --ignore-submodules=none >"$_sp_tmp/status" 2>/dev/null \
    || _sp_stop "the worktree's status could not be read"
  _sp_dirty=0
  while IFS= read -r -d '' _sp_rec; do
    [ "$_sp_rec" = "?? $_sp_marker" ] && continue
    case "$_sp_rec" in '?? '*) _sp_untracked=1 ;; esac
    _sp_dirty=$((_sp_dirty + 1))
    if [ "$_sp_dirty" -le 20 ]; then
      _sp_violate clean "the worktree is not clean: '$_sp_rec'; the spec pass leaves nothing uncommitted for the writer to inherit"
    fi
  done <"$_sp_tmp/status"
  [ "$_sp_dirty" -le 20 ] \
    || _sp_violate clean "the worktree is not clean: $_sp_dirty entries in all (the first 20 are named)"
  # An ignore, attribute or submodule file the spec commit does not hold, ignored
  # or not: listed with no exclude rules at all.
  Q ls-files -z --others >"$_sp_tmp/others" 2>/dev/null || _sp_stop "the worktree's untracked files could not be listed"
  _sp_rc=0
  tr '\0' '\n' <"$_sp_tmp/others" | grep -E '(^|/)[.]git(ignore|attributes|modules)$' >"$_sp_tmp/planted" || _sp_rc=$?
  [ "$_sp_rc" -le 1 ] || _sp_stop "the worktree's untracked files could not be scanned"
  while IFS= read -r _sp_rec; do
    _sp_violate clean "'$_sp_rec' is an untracked ignore, attribute or submodule file: it is not in the spec commit and could hide or reshape what the writer inherits"
  done <"$_sp_tmp/planted"
fi

# --- the test roots, as the BASE declares them -------------------------------------
_sp_manifest_rel=".claude/requirements.json"
_sp_roots_source="default"
printf 'tests\ntest\nspec\n' >"$_sp_tmp/roots"

# _sp_entry TREEISH NAME — the one ls-tree record of NAME directly in TREEISH, as
# "mode oid" on stdout; nothing when absent. A failed query is a stop.
_sp_entry() {
  P ls-tree -z --end-of-options "$1" -- "$2" >"$_sp_tmp/lstree" 2>/dev/null \
    || _sp_stop "the base tree could not be listed at '$(_sp_san "$2")'"
  local rec meta n=0
  while IFS= read -r -d '' rec; do
    n=$((n + 1))
    meta="${rec%%$'\t'*}"
    [ "${rec#*$'\t'}" = "$2" ] || _sp_stop "the base tree listed an unexpected entry for '$(_sp_san "$2")'"
    printf '%s %s\n' "${meta%% *}" "${meta##* }"
  done <"$_sp_tmp/lstree"
  [ "$n" -le 1 ] || _sp_stop "the base tree lists '$(_sp_san "$2")' more than once"
  return 0
}

_sp_dir_entry="$(_sp_entry "$_sp_base" .claude)"
_sp_manifest_oid=""
case "${_sp_dir_entry%% *}" in
  '') ;;                                  # no .claude at the base: no manifest
  040000)
    _sp_m_entry="$(_sp_entry "${_sp_base}:.claude" requirements.json)"
    case "${_sp_m_entry%% *}" in
      '') ;;                              # no manifest at the base: the defaults stand
      100644|100755) _sp_manifest_oid="${_sp_m_entry##* }" ;;
      *) _sp_stop "the base's $_sp_manifest_rel is not a regular file (mode ${_sp_m_entry%% *})" ;;
    esac
    ;;
  100644|100755) ;;                       # a file named .claude holds no manifest
  *) _sp_stop "the base's .claude is a symlink or submodule (mode ${_sp_dir_entry%% *}) — its manifest cannot be read" ;;
esac

# DEFERRED: AB#1014 — the root validation below re-implements the adoption
# checker's (_adopt_collect_roots, _adopt_accept_root); one shared helper is AB#1014.
if [ -n "$_sp_manifest_oid" ]; then
  _sp_mf="$_sp_tmp/manifest"
  P cat-file blob "$_sp_manifest_oid" >"$_sp_mf" 2>/dev/null \
    || _sp_stop "the base's $_sp_manifest_rel could not be read"
  _sp_nvals="$(jq -n '[inputs] | length' "$_sp_mf" 2>/dev/null)" || _sp_nvals=""
  [ "$_sp_nvals" = "1" ] || _sp_stop "the base's $_sp_manifest_rel is not exactly one JSON value"
  jq -e 'type == "object"' "$_sp_mf" >/dev/null 2>&1 \
    || _sp_stop "the base's $_sp_manifest_rel is not a JSON object"
  # Duplicate top-level keys: jq keeps the last, a reviewer reads the first
  # (the adoption checker refuses them the same way).
  _sp_dups="$(jq -rn --stream 'inputs | select((length == 2 and (.[0]|length) == 1) or (length == 1 and (.[0]|length) == 2)) | .[0][0] | tostring | @base64' \
      "$_sp_mf" 2>/dev/null | sort | uniq -d)" \
    || _sp_stop "the base's $_sp_manifest_rel could not be scanned for duplicate keys"
  [ -z "$_sp_dups" ] || _sp_stop "the base's $_sp_manifest_rel has a duplicate top-level key"

  if jq -e 'has("test_roots")' "$_sp_mf" >/dev/null 2>&1; then
    jq -e '.test_roots | type == "array" and length >= 1 and length <= 64 and (map(type == "string") | all)' \
      "$_sp_mf" >/dev/null 2>&1 \
      || _sp_stop "the base's $_sp_manifest_rel test_roots is not an array of 1 to 64 strings"
    _sp_count="$(jq -r '.test_roots | length' "$_sp_mf" 2>/dev/null)" || _sp_count=""
    [[ $_sp_count =~ ^[0-9]+$ ]] || _sp_stop "the base's test_roots could not be counted"
    : >"$_sp_tmp/roots"
    _sp_i=0
    while [ "$_sp_i" -lt "$_sp_count" ]; do
      # The shape test is made IN JQ, per index, on the value as the parser
      # sees it, before any shell construct can split or swallow a character.
      jq -e --argjson i "$_sp_i" '.test_roots[$i] | (length > 0) and (explode | all(. >= 32 and . <= 126))' \
        "$_sp_mf" >/dev/null 2>&1 \
        || _sp_stop "the base's test_roots entry $_sp_i is empty, or holds a control character or a non-ASCII byte"
      _sp_root="$(jq -r --argjson i "$_sp_i" '.test_roots[$i]' "$_sp_mf" 2>/dev/null)" || _sp_root=""
      _sp_i=$((_sp_i + 1))
      case "$_sp_root" in
        '') _sp_stop "the base's test_roots holds an empty root" ;;
        *[[:cntrl:]]*) _sp_stop "the base's test_roots holds a root with a control character" ;;
        /*) _sp_stop "the base's test root '$(_sp_san "$_sp_root")' is absolute" ;;
        '..'|'../'*|*/../*|*/..) _sp_stop "the base's test root '$(_sp_san "$_sp_root")' escapes the repository with '..'" ;;
      esac
      # Normalise: drop empty and `.` segments.
      _sp_norm=""
      _sp_rest="$_sp_root/"
      while [ -n "$_sp_rest" ]; do
        _sp_seg="${_sp_rest%%/*}"
        _sp_rest="${_sp_rest#*/}"
        case "$_sp_seg" in
          ''|.) ;;
          ..) _sp_stop "the base's test root '$(_sp_san "$_sp_root")' escapes the repository with '..'" ;;
          *) _sp_norm="${_sp_norm:+$_sp_norm/}$_sp_seg" ;;
        esac
      done
      case "$_sp_norm" in
        ''|.claude) _sp_stop "the base's test root '$(_sp_san "$_sp_root")' contains the manifest — the evidence may not live inside the file it is evidence for" ;;
      esac
      while IFS= read -r _sp_other; do
        [ -n "$_sp_other" ] || continue
        [ "$_sp_other" != "$_sp_norm" ] \
          || _sp_stop "the base's test root '$(_sp_san "$_sp_root")' is declared twice"
        case "$_sp_norm/" in
          "$_sp_other"/*) _sp_stop "the base's test root '$(_sp_san "$_sp_root")' is nested inside another declared root" ;;
        esac
        case "$_sp_other/" in
          "$_sp_norm"/*) _sp_stop "the base's test root '$(_sp_san "$_sp_root")' contains another declared root" ;;
        esac
      done <"$_sp_tmp/roots"
      printf '%s\n' "$_sp_norm" >>"$_sp_tmp/roots"
    done
    _sp_roots_source="base:$_sp_manifest_rel"
  fi
fi

# _sp_root_of PATH — print the test root PATH is under; fail when it is under none.
_sp_root_of() {
  local p="$1" r
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    case "$p" in "$r"/*) printf '%s' "$r"; return 0 ;; esac
  done <"$_sp_tmp/roots"
  return 1
}

# --- fork-point --------------------------------------------------------------------
P merge-base --all --end-of-options "$_sp_up" "$_sp_spec" >"$_sp_tmp/forks" 2>/dev/null \
  || _sp_stop "the merge base of the upstream and the spec commit could not be computed"
_sp_forks="$(tr '\n' ' ' <"$_sp_tmp/forks")"
_sp_forks="${_sp_forks% }"
[ "$_sp_forks" = "$_sp_base" ] \
  || _sp_violate fork-point "the base is not the item's fork point: the merge base of the upstream and the spec commit is '${_sp_forks:-none}'"

# --- linear --------------------------------------------------------------------------
_sp_rc=0
P merge-base --is-ancestor "$_sp_base" "$_sp_head" 2>/dev/null || _sp_rc=$?
case $_sp_rc in
  0) ;;
  1) _sp_violate linear "the base is not an ancestor of head" ;;
  *) _sp_stop "git merge-base --is-ancestor base head failed (exit $_sp_rc)" ;;
esac
_sp_merges="$(P rev-list --merges --count --end-of-options "${_sp_base}..${_sp_head}" 2>/dev/null)" \
  || _sp_stop "the merges in base..head could not be counted"
[[ $_sp_merges =~ ^[0-9]+$ ]] || _sp_stop "the merge count is not a number"
[ "$_sp_merges" -eq 0 ] \
  || _sp_violate linear "base..head holds $_sp_merges merge commit(s); non-linear history is refused, not guessed at"
_sp_commits="$(P rev-list --count --end-of-options "${_sp_base}..${_sp_head}" 2>/dev/null)" \
  || _sp_stop "base..head could not be counted"
[[ $_sp_commits =~ ^[0-9]+$ ]] || _sp_stop "the commit count is not a number"

# --- spec-first ------------------------------------------------------------------------
_sp_parents="$(P rev-list --parents -n 1 --end-of-options "$_sp_spec" 2>/dev/null)" \
  || _sp_stop "the spec commit's parents could not be read"
_sp_parents="${_sp_parents#"$_sp_spec"}"
_sp_parents="${_sp_parents# }"
if [ "$_sp_parents" != "$_sp_base" ]; then
  if [ -z "$_sp_parents" ]; then
    _sp_violate spec-first "the spec commit has no parent"
  else
    _sp_violate spec-first "the spec commit's parent(s) are $_sp_parents, not exactly the base"
  fi
fi

# --- descends ----------------------------------------------------------------------------
_sp_rc=0
P merge-base --is-ancestor "$_sp_spec" "$_sp_head" 2>/dev/null || _sp_rc=$?
case $_sp_rc in
  0) ;;
  1) _sp_violate descends "the spec commit is not head or an ancestor of head" ;;
  *) _sp_stop "git merge-base --is-ancestor spec head failed (exit $_sp_rc)" ;;
esac

# --- test-only ---------------------------------------------------------------------------
# --raw -z: one `:oldmode newmode oldsha newsha STATUS` record, then the path,
# NUL-terminated, so no path is quoted or split. --no-renames: a move reads as
# its delete and its add. base vs spec is the spec commit's own change whenever
# spec-first holds; when it does not, the item is already refused.
P diff-tree -r -z --raw --no-renames --no-ext-diff --ignore-submodules=none --end-of-options \
  "$_sp_base" "$_sp_spec" >"$_sp_tmp/diff" 2>/dev/null || _sp_stop "the spec commit's change could not be listed"
: >"$_sp_tmp/paths"
: >"$_sp_tmp/files"
_sp_n=0
_sp_meta=""
while IFS= read -r -d '' _sp_rec; do
  if [ -z "$_sp_meta" ]; then
    case "$_sp_rec" in
      :*) _sp_meta="$_sp_rec"; continue ;;
      *) _sp_stop "the spec commit's change did not parse" ;;
    esac
  fi
  _sp_path="$_sp_rec"
  # shellcheck disable=SC2086  # the meta record is five space-separated fields
  set -- $_sp_meta
  _sp_newmode="$2"
  _sp_status="$5"
  _sp_meta=""
  _sp_n=$((_sp_n + 1))
  jq -nc --arg p "$_sp_path" '$p' >>"$_sp_tmp/paths" || _sp_stop "a spec path could not be recorded"
  case "$_sp_status" in
    A|M) ;;
    *) _sp_violate test-only "'$_sp_path' is status $_sp_status in the spec commit; only an added or modified test file is accepted"; continue ;;
  esac
  case "$_sp_newmode" in
    100644|100755) ;;
    *) _sp_violate test-only "'$_sp_path' is mode $_sp_newmode in the spec commit; only a regular file is accepted"; continue ;;
  esac
  if ! _sp_r="$(_sp_root_of "$_sp_path")"; then
    _sp_violate test-only "'$_sp_path' is not under a test root"
    continue
  fi
  case "/${_sp_path#"$_sp_r"/}" in
    */.*) _sp_violate test-only "'$_sp_path' is a dot-file under its test root; it configures how other files are treated and is not an expectation"; continue ;;
  esac
  _sp_st=added
  [ "$_sp_status" = M ] && _sp_st=modified
  jq -nc --arg p "$_sp_path" --arg s "$_sp_st" '{path:$p, status:$s}' >>"$_sp_tmp/files" \
    || _sp_stop "a spec file could not be recorded"
done <"$_sp_tmp/diff"
[ -z "$_sp_meta" ] || _sp_stop "the spec commit's change ended mid-record"
[ "$_sp_n" -gt 0 ] || _sp_violate test-only "the spec commit changes no path; it records no expectation"

# --- the finding ----------------------------------------------------------------------
_sp_viol_json="$(jq -sc '.' "$_sp_tmp/violations")" || _sp_stop "the violations could not be rendered"
_sp_viol_n="$(printf '%s' "$_sp_viol_json" | jq 'length')" || _sp_stop "the violations could not be counted"
[[ $_sp_viol_n =~ ^[0-9]+$ ]] || _sp_stop "the violation count is not a number"

jq -n --arg mode "$_sp_mode" --arg base "$_sp_base" --arg spec "$_sp_spec" --arg head "$_sp_head" \
      --arg upstream "$_sp_up" --argjson commits "$_sp_commits" \
      --slurpfile spec_paths "$_sp_tmp/paths" --slurpfile spec_files "$_sp_tmp/files" \
      --rawfile roots "$_sp_tmp/roots" --arg test_roots_source "$_sp_roots_source" \
      --argjson violations "$_sp_viol_json" '
  {mode:$mode, base:$base, spec:$spec, head:$head, upstream:$upstream, commits:$commits,
   test_roots: ($roots | split("\n") | map(select(length > 0))), test_roots_source:$test_roots_source,
   spec_paths:$spec_paths, spec_files:$spec_files,
   accepted: ($violations | length == 0), violations:$violations}' \
  || _sp_stop "the finding could not be rendered"

if [ "$_sp_viol_n" -eq 0 ]; then
  _sp_announce "spec commit ${_sp_spec:0:12} is first after the fork point, changes only test paths ($_sp_n), and all $_sp_commits commit(s) descend from it ($_sp_mode)"
  exit 0
fi

_sp_announce "NOT THE SPEC-PASS SHAPE: $_sp_viol_n violation(s):"
while IFS= read -r _sp_line; do
  [ -n "$_sp_line" ] || continue
  _sp_announce "  - $(_sp_san "$_sp_line")"
done < <(printf '%s' "$_sp_viol_json" | jq -r '.[] | "\(.rule): \(.detail)"')
if [ "$_sp_untracked" -eq 1 ]; then
  _sp_announce "an untracked file counts even when info/exclude or a global excludes file ignores it: only the spec commit's committed .gitignore files are honoured. A file only those ignore (such as .DS_Store) is deleted by the operator, or ignored in the repository's committed .gitignore"
fi
_sp_announce "the item STOPS here (SKILL.md § 2c / § 2f)"
exit 3
