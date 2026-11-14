#!/usr/bin/env bash
#
# check-spec-pass.sh — is this item's history the spec-pass shape, and nothing
# else? And, before the writer is dispatched, which spec-pass tests are red?
#
# For an item that delivers requirement behaviour (REQ-995), the test-writer
# records failing expectations from the Requirement BEFORE the implementer is
# dispatched (home/skills/drain/SKILL.md § 2c). "Before" is a claim about git
# history, so it is checked against git history: the drain runs the HARNESS
# checkout's copy of this script after the spec pass, before the writer is
# dispatched, and again in § 2f before the push. Any non-zero exit is a STOP for
# the item.
#
# ---------------------------------------------------------------------------
# THE ONE ACCEPTED SHAPE (allowlist polarity)
# ---------------------------------------------------------------------------
# Accepted only when ALL of these hold; anything else is a violation (exit 3):
#
#   fork-point   the base is the item's fork point: the one merge base of the
#                upstream (the default branch's tip, `--upstream`) and the spec
#                commit. A base that is itself an item commit (a resumed or
#                taken-over branch, a re-entered § 2c) is refused, so earlier
#                item commits cannot hide below it.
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
# ledger) for what it is. Refusing modified files would forbid extending an
# existing test file; refusing files that declare no test would forbid the
# fixture a new test needs. Both are the reviewer's call, and they are named.
#
# --pre-writer adds, for the run between the spec pass and the writer:
#   tip          the worktree's HEAD is `--head`, and `--head` is `--spec`: the
#                spec commit is the tip, so it was not picked by its message.
#   clean        `git status --porcelain --untracked-files=all` in the worktree
#                is empty but for the work-item marker as an untracked file
#                (`?? .claude/wi-context.json`, change-flow.md § The work-item
#                marker; a repo that ignores it, as this one does, never lists
#                it) — the test-writer left no implementation, stub, or planted
#                `.gitmodules` / `.gitattributes` behind for the writer to
#                inherit.
#
# --pre-writer --tap FILE --scenarios N adds the RECORD (exit 3 on any failure):
#   spec-tests   the spec-pass tests are DERIVED FROM THE SPEC COMMIT, never
#                from an agent's report: every test declaration (bats
#                `@test "…"`/`@test '…'`; `it(`, `test(`, `specify(` with a
#                quoted first argument) that a spec file holds at the spec
#                commit and did not hold at the base. Each name must match
#                `REQ-<id>: <text>`, <text> printable ASCII without
#                " \ $ ` # < > { } and no outer space (so it reaches TAP
#                verbatim and cannot carry a frame token); none twice; at least
#                one.
#   coverage     the names cover at least N distinct scenarios, the scenario of
#                `REQ-<id>: <scenario> - <detail>` being the text before the
#                first ` - `. N is the count of `Scenario:` headings in the
#                linked Requirements' Behavior; that each name IS a scenario
#                title is the reviewer's to judge (SKILL.md § 2e).
#   tap          FILE (the validated verify_command's stdout, run in the
#                `--export` tree) is one TAP stream: exactly one plan `1..M`
#                before any result, and exactly M result lines numbered 1..M in
#                order. A line a test forges onto the TAP stream (bats fd 3)
#                adds a result line, so it breaks the count or the order.
#   result       each spec-pass test has exactly ONE result line whose
#                description is its name: `not ok` ⇒ `red` (it constrains the
#                change), `ok` ⇒ `pre-satisfied`. Missing, repeated, or carrying
#                a directive (`# skip`, `# TODO`) is a violation — never either.
#                What a red test failed ON (the missing implementation, or a
#                missing helper) is not mechanical; the reviewer judges it.
#
# ---------------------------------------------------------------------------
# WHERE THE VERDICT IS READ — a private, re-hashed copy (SR-1 / R1)
# ---------------------------------------------------------------------------
# A worktree writer can write everything git consults in the shared git dir:
# `refs/replace/*`, `info/grafts`, `objects/info/commit-graph*`, `shallow`,
# `objects/info/alternates`, a loose object file overwritten with other content
# under the same name, the repo and worktree config, a `.gitmodules` in the
# worktree. Every one of them can change what `git rev-list --parents` or `git
# diff-tree` reports there. So no verdict query runs in the item's repository:
# the four commits and their history are FETCHED (`git fetch <worktree> <sha>…`,
# protocol v2) into a private bare repository under this run's temp dir, and
# every history and tree query runs there. A fetch re-hashes every object it
# receives and re-reads every parent from the commit objects themselves, and
# upload-pack does not apply replace refs, so in the private copy:
#   - replace refs, grafts, a commit-graph, a shallow file and alternates of the
#     item's repository cannot change a parent or a tree, and the copy has none
#     of its own. Shown for replace refs (the real parents are read) and a graft
#     (the source omits the hidden parent's objects, and the fetch fails its
#     connectivity check: exit 65); a forged commit-graph can only do what a
#     graft does — omit objects — and fails the same way;
#   - an object whose content is not its name (a loose object file overwritten
#     under the same name) fails the fetch (exit 65);
#   - the copy's config is fresh, it has no worktree (no `.gitmodules` to read),
#     and `diff-tree` also runs with `--ignore-submodules=none`.
# Every inherited `GIT_*` variable is unset first (an inherited `GIT_DIR`
# overrides `-C`); then GIT_CONFIG_NOSYSTEM=1 and GIT_CONFIG_GLOBAL=/dev/null
# (git 2.32 or later is required for the second; an older git is exit 65),
# XDG_CONFIG_HOME in an empty temp dir, GIT_NO_REPLACE_OBJECTS=1,
# GIT_GRAFT_FILE=/dev/null, GIT_ATTR_NOSYSTEM=1, GIT_LITERAL_PATHSPECS=1 and
# core.commitGraph=false — belts, since the copy has none of these to read.
# (HOME is left alone: a fresh HOME costs Apple's git shim ~0.4 s per call.)
#
# RESIDUAL, stated honestly. Three commands still run IN the item's worktree:
# `rev-parse --show-toplevel`, `rev-parse HEAD` and, with --pre-writer, `status`
# — and the fetch's upload-pack runs in the item's repository. They read its
# repo config. upload-pack is built to be safe in an untrusted repository (its
# one code-running setting, uploadpack.packObjectsHook, is honoured from system
# and global config only, both neutralised here). `status` runs with
# core.fsmonitor=false and GIT_OPTIONAL_LOCKS=0, but a clean/smudge filter
# driver the repo config names still runs during `status`, and a filter, an
# assume-unchanged or skip-worktree bit, or an `info/exclude` entry can hide a
# change from it. That steers only the `clean` rule, which guards what the
# writer INHERITS; the record never reads the worktree — the verify_command runs
# in the `--export` tree, a fresh checkout of the spec commit out of the private
# copy, and the 2f bar runs in a clean clone. A filter driver in a worktree's
# shared config is a hazard to every `git -C "$WS"` call the drain makes, not
# this script's to close. The global config is neutralised for `status` too, so
# a file only the operator's global excludes ignore reads as untracked (a STOP).
# The upstream sha is read by the caller from `refs/remotes/origin/<base>`,
# which also lives in the shared git dir.
#
# Cost: one local fetch of the history reaching the four commits per run (about
# 1.5 s for this repository); --export adds one more local fetch and checkout.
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
#                      [--worktree DIR] [--quiet]
#                      [--pre-writer [--export DIR | --tap FILE --scenarios N]]
#
#   --base / --spec / --head / --upstream
#                 each a FULL object name (40 or 64 lowercase hex, all four the
#                 same length) naming a commit the worktree's repository hands
#                 over. Abbreviations and ref names are refused: a ref moves,
#                 and the check must judge exactly the commits recorded.
#   --worktree DIR  the item's worktree, its top level (default: the current
#                 directory).
#   --pre-writer  the run between the spec pass and the writer (tip, clean).
#   --export DIR  with --pre-writer and only when accepted: DIR (which must not
#                 exist) becomes a fresh checkout of the spec commit out of the
#                 private copy, for the verify_command's run.
#   --tap FILE --scenarios N
#                 with --pre-writer: derive the spec-pass tests and record each
#                 one's verdict from FILE (N: 1-999).
#
# stdout: the finding, as JSON (`mode`, `base`, `spec`, `head`, `upstream`,
# `commits`, `test_roots`, `test_roots_source`, `spec_paths`, `spec_files`,
# `accepted`, `violations[]` with `rule` and `detail`; with --tap also
# `scenarios`, `spec_tests[]` with `n`, `file`, `line`, `name`, `scenario`,
# `verdict`, and the counts `red` and `pre_satisfied`).
# stderr: the operator-facing summary.
#
# Exit codes:
#   0   accepted
#   3   VIOLATION — every violated rule is named on stderr and in `.violations`
#   64  usage error: a missing, unknown or malformed argument, mixed object
#       name lengths, a mode flag without --pre-writer, --export with --tap,
#       an --export path that exists, or not bash
#   65  cannot determine (fail closed — never reported as "accepted"): jq or
#       git missing, not the top level of a git worktree, a commit the
#       repository does not hand over (or hands over corrupt), the base's
#       manifest unreadable or malformed, an unreadable --tap file, or a git
#       query that failed

if [ -z "${BASH_VERSION:-}" ]; then
  echo "check-spec-pass.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi
if shopt -qo posix 2>/dev/null; then
  echo "check-spec-pass.sh requires bash, not POSIX mode (run it as 'bash check-spec-pass.sh')" >&2
  exit 64
fi

set -euo pipefail
export LC_ALL=C

_sp_quiet=0
_sp_announce() {
  [ "$_sp_quiet" -eq 1 ] && return 0
  echo "  drain[spec-pass]: $*" >&2
  return 0
}
_sp_usage() {
  echo "usage: check-spec-pass.sh --base SHA --spec SHA --head SHA --upstream SHA [--worktree DIR] [--quiet] [--pre-writer [--export DIR | --tap FILE --scenarios N]]" >&2
  exit 64
}
_sp_stop() {
  echo "  drain[spec-pass]: CANNOT DETERMINE — $1" >&2
  echo "  drain[spec-pass]: this is NOT 'the spec pass is in order' — the item stops here" >&2
  exit 65
}
# A value is printed to stderr without its control characters and bounded; the
# JSON on stdout carries it exactly (jq --arg escapes it).
_sp_san() { printf '%s' "$1" | tr -d '\000-\037\177' | cut -c1-200; }

_sp_base=""
_sp_spec=""
_sp_head=""
_sp_up=""
_sp_ws="."
_sp_pre=0
_sp_export=""
_sp_tap=""
_sp_scen=""

while [ "$#" -gt 0 ]; do
  case "$1" in
    --base) [ "$#" -ge 2 ] || _sp_usage; _sp_base="$2"; shift 2 ;;
    --spec) [ "$#" -ge 2 ] || _sp_usage; _sp_spec="$2"; shift 2 ;;
    --head) [ "$#" -ge 2 ] || _sp_usage; _sp_head="$2"; shift 2 ;;
    --upstream) [ "$#" -ge 2 ] || _sp_usage; _sp_up="$2"; shift 2 ;;
    --worktree) [ "$#" -ge 2 ] || _sp_usage; _sp_ws="$2"; shift 2 ;;
    --export) [ "$#" -ge 2 ] || _sp_usage; _sp_export="$2"; shift 2 ;;
    --tap) [ "$#" -ge 2 ] || _sp_usage; _sp_tap="$2"; shift 2 ;;
    --scenarios) [ "$#" -ge 2 ] || _sp_usage; _sp_scen="$2"; shift 2 ;;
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
if [ "$_sp_pre" -eq 0 ] && [ -n "$_sp_export$_sp_tap$_sp_scen" ]; then
  echo "check-spec-pass.sh: --export, --tap and --scenarios need --pre-writer" >&2; _sp_usage
fi
if [ -n "$_sp_export" ] && [ -n "$_sp_tap$_sp_scen" ]; then
  echo "check-spec-pass.sh: --export and --tap are separate runs (the verify_command runs between them)" >&2; _sp_usage
fi
if [ -n "$_sp_tap" ] || [ -n "$_sp_scen" ]; then
  [ -n "$_sp_tap" ] && [ -n "$_sp_scen" ] \
    || { echo "check-spec-pass.sh: --tap and --scenarios go together" >&2; _sp_usage; }
  [[ $_sp_scen =~ ^[1-9][0-9]{0,2}$ ]] \
    || { echo "check-spec-pass.sh: --scenarios is not a count of 1 to 999" >&2; _sp_usage; }
fi
if [ -n "$_sp_export" ]; then
  [ ! -e "$_sp_export" ] && [ ! -L "$_sp_export" ] \
    || { echo "check-spec-pass.sh: --export names a path that exists" >&2; _sp_usage; }
fi
_sp_mode=history
[ "$_sp_pre" -eq 1 ] && _sp_mode=pre-writer
[ -n "$_sp_tap" ] && _sp_mode=record

# --- the environment: nothing inherited steers git --------------------------------
for _sp_v in ${!GIT_@}; do
  unset "$_sp_v"
done

command -v jq >/dev/null 2>&1 || _sp_stop "jq is required"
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
  GIT_TERMINAL_PROMPT=0 GIT_OPTIONAL_LOCKS=0
: >"$_sp_tmp/violations"

_sp_violate() {
  jq -nc --arg rule "$1" --arg detail "$2" '{rule:$rule, detail:$detail}' >>"$_sp_tmp/violations" \
    || _sp_stop "a violation could not be recorded"
}

# --- the worktree: its top level, and (pre-writer) its tip and its cleanliness ------
[ -d "$_sp_ws" ] || _sp_stop "'$(_sp_san "$_sp_ws")' is not a directory"
_sp_ws_abs="$(cd -P -- "$_sp_ws" 2>/dev/null && pwd -P)" || _sp_stop "'$(_sp_san "$_sp_ws")' cannot be resolved"
W() { git -C "$_sp_ws_abs" -c core.fsmonitor=false -c core.untrackedCache=false "$@"; }
_sp_top="$(W rev-parse --show-toplevel 2>/dev/null)" || _sp_top=""
[ -n "$_sp_top" ] || _sp_stop "'$(_sp_san "$_sp_ws")' is not a git repository"
_sp_top="$(cd -P -- "$_sp_top" 2>/dev/null && pwd -P)" || _sp_top=""
[ "$_sp_top" = "$_sp_ws_abs" ] || _sp_stop "'$(_sp_san "$_sp_ws")' is not the top level of a git worktree"

_sp_marker=".claude/wi-context.json"
if [ "$_sp_pre" -eq 1 ]; then
  _sp_tip="$(W rev-parse --verify --quiet HEAD 2>/dev/null)" || _sp_tip=""
  [ -n "$_sp_tip" ] || _sp_stop "the worktree has no HEAD"
  [ "$_sp_tip" = "$_sp_head" ] \
    || _sp_violate tip "the worktree's HEAD is $_sp_tip, not --head $_sp_head"
  [ "$_sp_head" = "$_sp_spec" ] \
    || _sp_violate tip "--head is not the spec commit — before the writer is dispatched, the spec commit is the tip"
  W status --porcelain=v1 -z --untracked-files=all --ignore-submodules=none >"$_sp_tmp/status" 2>/dev/null \
    || _sp_stop "the worktree's status could not be read"
  _sp_dirty=0
  while IFS= read -r -d '' _sp_rec; do
    [ "$_sp_rec" = "?? $_sp_marker" ] && continue
    _sp_dirty=$((_sp_dirty + 1))
    if [ "$_sp_dirty" -le 20 ]; then
      _sp_violate clean "the worktree is not clean: '$_sp_rec' — the spec pass leaves nothing uncommitted for the writer to inherit"
    fi
  done <"$_sp_tmp/status"
  [ "$_sp_dirty" -le 20 ] \
    || _sp_violate clean "the worktree is not clean: $_sp_dirty entries in all (the first 20 are named)"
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
  || _sp_violate linear "base..head holds $_sp_merges merge commit(s) — non-linear history is refused, not guessed at"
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
: >"$_sp_tmp/blobs"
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
  _sp_oldoid="$3"
  _sp_newoid="$4"
  _sp_status="$5"
  _sp_meta=""
  _sp_n=$((_sp_n + 1))
  jq -nc --arg p "$_sp_path" '$p' >>"$_sp_tmp/paths" || _sp_stop "a spec path could not be recorded"
  case "$_sp_status" in
    A|M) ;;
    *) _sp_violate test-only "'$_sp_path' is status $_sp_status in the spec commit — only an added or modified test file is accepted"; continue ;;
  esac
  case "$_sp_newmode" in
    100644|100755) ;;
    *) _sp_violate test-only "'$_sp_path' is mode $_sp_newmode in the spec commit — only a regular file is accepted"; continue ;;
  esac
  if ! _sp_r="$(_sp_root_of "$_sp_path")"; then
    _sp_violate test-only "'$_sp_path' is not under a test root"
    continue
  fi
  case "/${_sp_path#"$_sp_r"/}" in
    */.*) _sp_violate test-only "'$_sp_path' is a dot-file under its test root — it configures how other files are treated and is not an expectation"; continue ;;
  esac
  _sp_st=added
  [ "$_sp_status" = M ] && _sp_st=modified
  jq -nc --arg p "$_sp_path" --arg s "$_sp_st" '{path:$p, status:$s}' >>"$_sp_tmp/files" \
    || _sp_stop "a spec file could not be recorded"
  printf '%s %s %s\n' "$_sp_status" "$_sp_oldoid" "$_sp_newoid" >>"$_sp_tmp/blobs"
done <"$_sp_tmp/diff"
[ -z "$_sp_meta" ] || _sp_stop "the spec commit's change ended mid-record"
[ "$_sp_n" -gt 0 ] || _sp_violate test-only "the spec commit changes no path — it records no expectation"

# --- the record: the spec-pass tests, and each one's verdict ----------------------------
# A test declaration, loosely (anything that starts like one) and strictly (the
# name this record can carry). A loose match that is not a strict one is a
# violation, never skipped: a test the record cannot name is a test it cannot
# judge.
# shellcheck disable=SC2016  # jq programs and a regex, not shell expansions
_sp_decls_prog='
  def loose: test("\\A[ \\t]*(@test[ \\t]|(it|test|specify)[ \\t]*\\([ \\t]*[\"\u0027])");
  def strict:
    capture("\\A[ \\t]*(@test[ \\t]+|(it|test|specify)[ \\t]*\\([ \\t]*)(\"(?<d>[^\"]*)\"|\u0027(?<s>[^\u0027]*)\u0027)")
    | (.d // .s);
  def decls:
    [ split("\n") | to_entries[] | select(.value | loose)
      | { line: (.key + 1), name: ((.value | strict) // null) } ];
  ($old | decls | map(.name)) as $before
  | $new | decls[] | .name as $nm | select($nm == null or (($before | index([$nm])) == null))
  | {file: $files[$k - 1].path, line, name}'
# Printable ASCII without " # $ < > \ ` { }, and no outer space.
_sp_name_re='\AREQ-[0-9]{1,18}: [!%&\x27()*+,./0-9:;=?@A-Z\[\]^_a-z|~-]([ !%&\x27()*+,./0-9:;=?@A-Z\[\]^_a-z|~-]{0,198}[!%&\x27()*+,./0-9:;=?@A-Z\[\]^_a-z|~-])?\z'

if [ "$_sp_mode" = record ]; then
  if [ ! -f "$_sp_tap" ] || [ ! -r "$_sp_tap" ]; then _sp_stop "the --tap file cannot be read"; fi
  : >"$_sp_tmp/decls"
  _sp_k=0
  while IFS=' ' read -r _sp_status _sp_oldoid _sp_newoid; do
    _sp_k=$((_sp_k + 1))
    P cat-file blob "$_sp_newoid" >"$_sp_tmp/new" 2>/dev/null || _sp_stop "a spec file could not be read"
    : >"$_sp_tmp/old"
    if [ "$_sp_status" = M ]; then
      P cat-file blob "$_sp_oldoid" >"$_sp_tmp/old" 2>/dev/null || _sp_stop "a spec file's base version could not be read"
    fi
    jq -nc --rawfile new "$_sp_tmp/new" --rawfile old "$_sp_tmp/old" \
      --slurpfile files "$_sp_tmp/files" --argjson k "$_sp_k" "$_sp_decls_prog" >>"$_sp_tmp/decls" 2>/dev/null \
      || _sp_stop "the test declarations of a spec file could not be read"
  done <"$_sp_tmp/blobs"

  # The TAP stream, and each spec-pass test's own result line. Everything here
  # is computed in jq on the files; no name reaches a shell construct.
  jq -n --rawfile tap "$_sp_tap" --slurpfile decls "$_sp_tmp/decls" \
        --arg re "$_sp_name_re" --argjson scen "$_sp_scen" '
    def v($r; $d): {rule:$r, detail:$d};
    ($tap | split("\n")) as $lines
    | [ $lines[] | select(test("\\A1\\.\\.[0-9]+\\z")) ] as $plans
    | [ $lines | to_entries[] | select(.value | test("\\A(not )?ok( |\\z)")) ] as $res
    | [ $lines | to_entries[] | select(.value | test("\\A1\\.\\.[0-9]+\\z")) | .key ] as $plan_at
    | ($res | map(.value | capture("\\A(?<s>ok|not ok) (?<n>[0-9]{1,9})(?: (?<d>.*))?\\z"))) as $parsed
    | (if ($plans | length) == 1 then ($plans[0] | ltrimstr("1..") | tonumber) else null end) as $m
    | [ $decls[] | . as $t
        | if $t.name == null then v("spec-tests"; "\($t.file):\($t.line) declares a test whose name the record cannot read")
          elif ($t.name | test($re) | not) then v("spec-tests"; "\($t.file):\($t.line) is not named REQ-<id>: <text> in printable ASCII without \" \\ $ ` # < > { }")
          else empty end ] as $name_v
    | [ $decls[] | select(.name != null) | .name ] as $names
    | [ $names | group_by(.)[] | select(length > 1) | .[0] ] as $dupnames
    | ([ $decls[] | select(.name != null and (.name | test($re)))
         | .name | capture("\\AREQ-(?<id>[0-9]+): (?<t>.*)\\z") | "\(.id)\t\(.t | split(" - ")[0])" ]
       | unique | length) as $groups
    | [ if ($decls | length) == 0 then v("spec-tests"; "the spec commit declares no new test — it records no expectation the drain can run") else empty end,
        ($dupnames[] | v("spec-tests"; "a spec-pass test name is declared twice: \(.)")),
        $name_v[],
        (if $groups < $scen then v("coverage"; "the spec-pass tests name \($groups) distinct scenario(s); the Requirement has \($scen)") else empty end),
        (if ($plans | length) != 1 then v("tap"; "the TAP stream holds \($plans | length) plan line(s), not one")
         elif ($res | length) > 0 and $plan_at[0] > $res[0].key then v("tap"; "the TAP plan comes after a result line")
         else empty end),
        (if ($parsed | length) != ($res | length) then v("tap"; "a TAP result line does not parse") else empty end),
        (if $m != null and (($res | length) != $m or ([range(0; $parsed | length)] | any(. as $i | ($parsed[$i].n | tonumber) != $i + 1)))
         then v("tap"; "the TAP stream does not hold exactly the planned \($m) results numbered 1..\($m) in order — a forged or lost result line")
         else empty end)
      ] as $stream_v
    | [ $decls | to_entries[] | select(.value.name != null and (.value.name | test($re)))
        | .value as $t | (.key + 1) as $n
        | [ $parsed[] | (.d // "" | ltrimstr("- ")) as $d
            | select($d == $t.name or ($d | startswith($t.name + " #"))) | {s, d:$d} ] as $hits
        | $t + {n:$n, scenario: ($t.name | capture("\\AREQ-[0-9]+: (?<t>.*)\\z").t | split(" - ")[0]),
                hits:$hits} ] as $tests
    | [ $tests[] | . as $t
        | if ($t.hits | length) == 0 then v("result"; "spec-pass test \($t.n) has no result line in the TAP stream")
          elif ($t.hits | length) > 1 then v("result"; "spec-pass test \($t.n) has \($t.hits | length) result lines")
          elif $t.hits[0].d != $t.name then v("result"; "spec-pass test \($t.n) carries a TAP directive (skip / TODO) — neither red nor pre-satisfied")
          else empty end ] as $result_v
    | [ $tests[] | del(.hits) + {verdict: (if (.hits | length) == 1 and .hits[0].d == .name
                                           then (if .hits[0].s == "ok" then "pre-satisfied" else "red" end)
                                           else null end)} ] as $out
    | { violations: ($stream_v + $result_v), spec_tests: $out,
        red: ([ $out[] | select(.verdict == "red") ] | length),
        pre_satisfied: ([ $out[] | select(.verdict == "pre-satisfied") ] | length) }
  ' >"$_sp_tmp/record" 2>/dev/null || _sp_stop "the TAP stream could not be read against the spec-pass tests"
  jq -c '.violations[]' "$_sp_tmp/record" >>"$_sp_tmp/violations" || _sp_stop "the record's violations could not be read"
else
  printf '%s\n' '{"violations":[],"spec_tests":[],"red":0,"pre_satisfied":0}' >"$_sp_tmp/record"
fi

# --- the finding ----------------------------------------------------------------------
_sp_viol_json="$(jq -sc '.' "$_sp_tmp/violations")" || _sp_stop "the violations could not be rendered"
_sp_viol_n="$(printf '%s' "$_sp_viol_json" | jq 'length')" || _sp_stop "the violations could not be counted"
[[ $_sp_viol_n =~ ^[0-9]+$ ]] || _sp_stop "the violation count is not a number"

# The export, only when accepted, and before the finding is printed: a finding
# on stdout always means the export (when asked for) is in place.
if [ "$_sp_viol_n" -eq 0 ] && [ -n "$_sp_export" ]; then
  # A fresh checkout of the spec commit out of the private copy: the system as
  # it was plus the expectations, and nothing the worktree holds besides.
  # upload-pack hands over only what a ref reaches, so the copy names it.
  _sp_exported=0
  if P update-ref refs/heads/spec "$_sp_spec" >/dev/null 2>&1 \
     && git init -q --template= --object-format="$_sp_fmt" "$_sp_export" >/dev/null 2>&1 \
     && git -C "$_sp_export" -c protocol.version=2 fetch -q --no-tags --no-write-fetch-head \
          --no-recurse-submodules --end-of-options "$_sp_priv" "$_sp_spec" >/dev/null 2>&1 \
     && git -C "$_sp_export" -c advice.detachedHead=false checkout -q --detach "$_sp_spec" >/dev/null 2>&1; then
    _sp_exported=1
  fi
  [ "$_sp_exported" -eq 1 ] || _sp_stop "the spec commit could not be exported to '$(_sp_san "$_sp_export")'"
  _sp_announce "exported the spec commit ${_sp_spec:0:12} to $(_sp_san "$_sp_export")"
fi

jq -n --arg mode "$_sp_mode" --arg base "$_sp_base" --arg spec "$_sp_spec" --arg head "$_sp_head" \
      --arg upstream "$_sp_up" --argjson commits "$_sp_commits" \
      --slurpfile spec_paths "$_sp_tmp/paths" --slurpfile spec_files "$_sp_tmp/files" \
      --rawfile roots "$_sp_tmp/roots" --arg test_roots_source "$_sp_roots_source" \
      --argjson violations "$_sp_viol_json" --slurpfile record "$_sp_tmp/record" \
      --arg scen "$_sp_scen" '
  {mode:$mode, base:$base, spec:$spec, head:$head, upstream:$upstream, commits:$commits,
   test_roots: ($roots | split("\n") | map(select(length > 0))), test_roots_source:$test_roots_source,
   spec_paths:$spec_paths, spec_files:$spec_files,
   accepted: ($violations | length == 0), violations:$violations}
  + (if $mode == "record"
     then {scenarios: ($scen | tonumber), spec_tests: $record[0].spec_tests,
           red: $record[0].red, pre_satisfied: $record[0].pre_satisfied}
     else {} end)' \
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
_sp_announce "the item STOPS here (SKILL.md § 2c / § 2f)"
exit 3
