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
set -euo pipefail

REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
CLAUDE_DIR="$HOME/.claude"

MODE=apply
DO_MCP=1

for arg in "$@"; do
  case "$arg" in
    --dry-run) MODE=dry-run ;;
    --check)   MODE=check ;;
    --no-mcp)  DO_MCP=0 ;;
    -h|--help)
      sed -n '2,17p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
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
runtime_entries() {
  git -C "$REPO_DIR" status --porcelain=v1 --ignored=matching --untracked-files=normal 2>&1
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
  local entries entries_rc=0
  entries="$(runtime_entries)" || entries_rc=$?
  if [ "$entries_rc" -ne 0 ]; then
    bad "cannot enumerate runtime entries — git status failed (exit $entries_rc): $entries. Refusing to migrate."
    return 1
  fi

  say "== De-symlink migration =="
  act "rm $CLAUDE_DIR (symlink → $REPO_DIR)"
  act "mkdir $CLAUDE_DIR"

  local -a runtime=() untracked=()
  local line entry_status path
  while IFS= read -r line; do
    entry_status="${line:0:2}"
    path="${line:3}"
    path="${path%/}"
    [ -n "$path" ] || continue
    case "$path" in
      .DS_Store|*/.DS_Store) continue ;;
    esac
    case "$entry_status" in
      '!!') runtime+=("$path") ;;
      '??') untracked+=("$path") ;;
    esac
  done <<<"$entries"

  for path in "${untracked[@]}"; do
    warn "untracked '$path' left in the repo tree — commit it or add it to .gitignore, then re-run"
  done

  if do_apply; then
    rm "$CLAUDE_DIR"
    mkdir -p "$CLAUDE_DIR"
  else
    VIRTUAL_MIGRATION=1
  fi

  for path in "${runtime[@]}"; do
    act "move runtime entry $path → $CLAUDE_DIR/$path"
    if do_apply; then
      mkdir -p "$CLAUDE_DIR/$(dirname "$path")"
      mv "$REPO_DIR/$path" "$CLAUDE_DIR/$path"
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

  # Skills are linked per-skill rather than as one directory so a machine can
  # keep local-only skills in ~/.claude/skills alongside the shared ones.
  do_apply && mkdir -p "$CLAUDE_DIR/skills"
  for entry in "$REPO_DIR"/home/skills/*/; do
    [ -d "$entry" ] || continue
    local name
    name="$(basename "$entry")"
    link_to "$CLAUDE_DIR/skills/$name" "$REPO_DIR/home/skills/$name"
  done
  say ""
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

render_settings() {
  # Deep merge: machine overlay wins on conflicting leaf keys.
  # In --dry-run the overlay may not have been seeded yet; fall back to the
  # example so the rendered preview still reflects what apply would write.
  local machine_src="$CLAUDE_DIR/settings.machine.json"
  [ -f "$machine_src" ] || machine_src="$REPO_DIR/home/settings.machine.example.json"
  jq -S -n --arg note "$GENERATED_NOTE" \
    --slurpfile base "$REPO_DIR/home/settings.base.json" \
    --slurpfile machine "$machine_src" \
    '($base[0] * ($machine[0] | del(._comment))) | {_generated: $note} + .'
}

generate_settings() {
  say "== Settings =="
  seed_machine_settings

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
      act "backup $out → $backup"
      do_apply && cp "$out" "$backup"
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

register_mcp() {
  [ "$DO_MCP" -eq 1 ] || { say "== MCP == (skipped: --no-mcp)"; say ""; return 0; }
  say "== MCP =="
  if ! command -v claude >/dev/null 2>&1; then
    warn "claude CLI not on PATH — skipping MCP registration"
    say ""
    return 0
  fi

  local secrets="$CLAUDE_DIR/secrets.env"
  if [ ! -f "$secrets" ]; then
    warn "no $secrets — skipping MCP registration"
    say ""
    return 0
  fi

  set -a
  # shellcheck disable=SC1090
  . "$secrets"
  set +a

  case "${AZURE_DEVOPS_PAT:-}" in
    ""|YOUR-PAT-TOKEN-HERE)
      warn "AZURE_DEVOPS_PAT not set in secrets.env — skipping azure-devops MCP"
      say ""
      return 0
      ;;
  esac

  act "register azure-devops MCP (user scope)"
  if do_apply; then
    # Idempotent: drop any prior user-scope registration, then add.
    claude mcp remove azure-devops --scope user >/dev/null 2>&1 || true
    # AZURE_DEVOPS_AUTH_METHOD=pat is required — without it the server ignores
    # the PAT and falls back to interactive auth, which fails headless.
    claude mcp add azure-devops --scope user \
      -e "AZURE_DEVOPS_ORG_URL=${AZURE_DEVOPS_ORG_URL:-}" \
      -e "AZURE_DEVOPS_PAT=${AZURE_DEVOPS_PAT}" \
      -e "AZURE_DEVOPS_DEFAULT_PROJECT=${AZURE_DEVOPS_DEFAULT_PROJECT:-}" \
      -e "AZURE_DEVOPS_AUTH_METHOD=pat" \
      -- npx -y @tiberriver256/mcp-server-azure-devops >/dev/null
  fi
  say ""
}

# ── Step E: --check ───────────────────────────────────────────────────────────
check_projection() {
  say "== Check =="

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

  local entry name
  for entry in "$REPO_DIR"/home/skills/*/; do
    [ -d "$entry" ] || continue
    name="$(basename "$entry")"
    check_link "$CLAUDE_DIR/skills/$name" "$REPO_DIR/home/skills/$name"
  done

  # settings.json: real file, parses, generated, not stale vs either input.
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
    local out_mtime base_mtime machine_mtime
    out_mtime="$(mtime "$out")"
    base_mtime="$(mtime "$REPO_DIR/home/settings.base.json")"
    machine_mtime="$(mtime "$CLAUDE_DIR/settings.machine.json")"
    if [ "$out_mtime" -lt "$base_mtime" ] || [ "$out_mtime" -lt "$machine_mtime" ]; then
      bad "$out is older than its inputs — re-run 'bash scripts/install.sh'"
    else
      ok "$out is at least as new as its inputs"
    fi
  fi

  # Source-tree purity: no git-ignored runtime entries left in the repo tree.
  # Only '!!' (ignored) entries count — a plain-untracked '??' file is the
  # user's business, not runtime leakage, and must not fail the check.
  local -a stragglers=()
  local purity_out purity_rc=0
  purity_out="$(runtime_entries)" || purity_rc=$?
  if [ "$purity_rc" -ne 0 ]; then
    bad "could not inspect the repo tree for runtime entries — git status failed (exit $purity_rc): $purity_out"
  else
    local line path entry_status
    while IFS= read -r line; do
      entry_status="${line:0:2}"
      path="${line:3}"
      path="${path%/}"
      [ -n "$path" ] || continue
      case "$path" in
        .DS_Store|*/.DS_Store) continue ;;
      esac
      [ "$entry_status" = '!!' ] && stragglers+=("$path")
    done <<<"$purity_out"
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

  say ""
  if [ "$fail" -ne 0 ]; then
    say "check FAILED (${#failures[@]} problem(s)):"
    printf '  - %s\n' "${failures[@]}"
    return 1
  fi
  say "check passed."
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
mtime() {
  [ -e "$1" ] || { echo 0; return; }
  stat -f %m "$1" 2>/dev/null || stat -c %Y "$1"
}
perms() {
  stat -f '%Lp' "$1" 2>/dev/null || stat -c '%a' "$1"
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
say "dotfiles-claude install ($MODE)"
say "  repo:    $REPO_DIR"
say "  runtime: $CLAUDE_DIR"
say ""

if [ "$MODE" = check ]; then
  check_projection
  exit $?
fi

migrate_from_symlink || exit 1
project_tree
generate_settings
seed_secrets
register_mcp
deprecation_notice

if [ "$fail" -ne 0 ]; then
  say "install FAILED (${#failures[@]} problem(s)):"
  printf '  - %s\n' "${failures[@]}"
  exit 1
fi

if [ "$MODE" = dry-run ]; then
  say "dry run — nothing was changed."
else
  say "Done. Verify with: bash scripts/install.sh --check"
fi
