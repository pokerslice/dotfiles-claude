#!/usr/bin/env bats
# REQ-1030 -- the installed release cannot be modified from within an agent
# session.
#
# Spec pass (REQ-995), written from the Requirement and the tree at its base.
# The Operator rolls out / rolls back / repairs / checks a release; the Agent
# attempts to modify, replace or remove an installed artifact.
#
# A session's platform cannot be started in a test. What is asserted is what the
# platform reads: the settings a real rollout renders into a throwaway HOME
# (permissions.deny, sandbox.*, PreToolUse hooks). That the platform honours
# them is not shown here. Throwaway HOME, store, origin and clone only.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
load '../lib/fixture-repo'

REL_A=v9.0.1
REL_B=v9.0.2

g() {
  git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c tag.gpgsign=false \
      -c user.name=spec -c user.email=spec@example.invalid "$@"
}

mkrelease() {
  local dir="$1" tag="$2"
  printf '\nrelease-marker: %s\n' "$tag" >> "$dir/home/CLAUDE.md"
  printf '%s\n' "$tag" > "$dir/home/hooks/release-marker"
  g -C "$dir" add -A
  g -C "$dir" commit -q -m "release $tag"
  g -C "$dir" tag "$tag"
}

publish() { g -C "$1" push -q origin "HEAD:refs/heads/main" "refs/tags/$2"; }

setup_file() {
  local t="$BATS_FILE_TMPDIR/template" f
  local -a overlay=("scripts/install.sh" "home/settings.base.json")
  for f in "$REPO_ROOT"/home/hooks/*; do overlay+=("home/hooks/${f##*/}"); done
  fixture_repo_build_template "$REPO_ROOT" "$t" "${overlay[@]}"
  g -C "$t" checkout -q -B main
  g -C "$t" add -A
  g -C "$t" commit -q --allow-empty -m "fixture base"
  mkrelease "$t" "$REL_A"
  # release B brings an artifact of each kind that release A does not have
  mkdir -p "$t/home/skills/added-in-b"
  printf -- '---\nname: added-in-b\ndescription: fixture\n---\n' > "$t/home/skills/added-in-b/SKILL.md"
  printf 'added in b\n' > "$t/home/agents/added-in-b.md"
  mkrelease "$t" "$REL_B"
}

setup() {
  PARENT="$BATS_TEST_TMPDIR/p"; mkdir -p "$PARENT"; PARENT="$(cd -P "$PARENT" && pwd)"
  export HOME="$BATS_TEST_TMPDIR/home"; mkdir -p "$HOME"; HOME="$(cd -P "$HOME" && pwd)"
  fixture_installer_env
  CLAUDE_DIR="$HOME/.claude"
  STORE="$HOME/.claude-harness"
  mkdir -p "$CLAUDE_DIR"
  cd "$PARENT"
  WS="$PARENT/ws"
  fixture_repo_copy "$BATS_FILE_TMPDIR/template" "$WS"
  ORIGIN="$PARENT/origin.git"
  git clone -q --bare "$BATS_FILE_TMPDIR/template" "$ORIGIN"
  g -C "$WS" remote set-url origin "$ORIGIN"
}

# A rollout seals the release's directories read-only.
teardown() { chmod -R u+w "$BATS_TEST_TMPDIR" 2>/dev/null || true; }

rollout()  {
  [ -e "$CLAUDE_HARNESS_STORE/origin" ] || fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$ORIGIN"
  run bash "$WS/scripts/install.sh" --no-mcp --release "$1"
}
operator() { run bash "$WS/scripts/install.sh" --no-mcp "$@"; }
check()    { operator --check; }

# The installed artifacts, one "path under ~/.claude|path in the release" per
# file: what each link projects, each first-party skill and each forge port file.
installed_artifacts() {
  local rel="$STORE/releases/$1" pair link src f name
  for pair in "agents:home/agents" "hooks:home/hooks" "boards:scripts/boards" "templates:templates"; do
    link="${pair%%:*}" src="${pair#*:}"
    while IFS= read -r f; do printf '%s/%s|%s/%s\n' "$link" "$f" "$src" "$f"; done \
      < <(cd "$rel/$src" && find . -type f | sed 's|^\./||' | LC_ALL=C sort)
  done
  printf 'CLAUDE.md|home/CLAUDE.md\n'
  for f in "$rel"/home/skills/*/; do
    name="$(basename "$f")"
    printf 'skills/%s/SKILL.md|home/skills/%s/SKILL.md\n' "$name" "$name"
  done
  for f in "$rel"/scripts/forge/*.sh; do
    name="$(basename "$f")"
    [ "$name" = queue.sh ] || printf 'forge/%s|scripts/forge/%s\n' "$name" "$name"
  done
}

# Every spelling an installed artifact of release $1 is reached by.
artifact_paths() {
  local tag="$1" at in_rel
  while IFS='|' read -r at in_rel; do
    printf '%s\n' "$CLAUDE_DIR/$at" "$STORE/current/$in_rel" "$STORE/releases/$tag/$in_rel"
  done < <(installed_artifacts "$tag")
  printf '%s\n' "$CLAUDE_DIR/settings.json" "$STORE/current" "$STORE/origin"
}

# undenied <settings> [edits|commands] -- of the paths on stdin, those <settings>
# leave open to the edit tools (no permissions.deny rule matches) or to a sandboxed
# command (no denyWrite entry covers them); without a second word, to either of the
# two. Neither mechanism stands in for the other. A permissions.deny Edit rule is matched as a path pattern (~/ is the
# home directory, // the filesystem root, * stays within a segment, ** does
# not, and "x/**" is what is inside x, not x itself). A
# sandbox.filesystem.denyWrite entry covers its path and everything below.
undenied() {
  python3 -I -c '
import json, re, sys
settings, home, kind = sys.argv[1:4]
with open(settings) as fh:
    s = json.load(fh)
def expand(p):
    if p == "~" or p.startswith("~/"):
        return home + p[1:]
    if p.startswith("$HOME"):
        return home + p[5:]
    if p.startswith("//"):
        return p[1:]
    return p
def rx(p):
    out, i = "", 0
    while i < len(p):
        if p.startswith("/**/", i):
            out += "/(?:.*/)?"; i += 4
        elif p.startswith("**", i):
            out += ".*"; i += 2
        elif p[i] == "*":
            out += "[^/]*"; i += 1
        else:
            out += re.escape(p[i]); i += 1
    return re.compile(out + r"\Z")
rules = [rx(expand(r[5:-1])) for r in s.get("permissions", {}).get("deny", [])
         if r.startswith("Edit(") and r.endswith(")")]
trees = []
for d in s.get("sandbox", {}).get("filesystem", {}).get("denyWrite", []):
    d = expand(d)
    if d.endswith("/**"):
        d = d[:-3]
    trees.append(d.rstrip("/"))
for path in sys.stdin.read().splitlines():
    edits = any(r.match(path) for r in rules)
    commands = any(path == t or path.startswith(t + "/") for t in trees)
    if not {"edits": edits, "commands": commands, "either": edits and commands}[kind]:
        print(path)
' "$1" "$HOME" "${2:-either}"
}

# Of the paths on stdin, those a sandbox write grant of the settings reaches
# (the session's own project and temp directories aside).
granted_by_allow_write() {
  local roots root path
  roots="$(jq -r '.sandbox.filesystem.allowWrite[]? | select(startswith("${") | not)' "$CLAUDE_DIR/settings.json")"
  while IFS= read -r path; do
    while IFS= read -r root; do
      [ -n "$root" ] || continue
      root="${root/#\~/$HOME}"; root="${root%/\*\*}"; root="${root%/}"
      case "$path/" in "$root"/*) printf '%s (granted by %s)\n' "$path" "$root" ;; esac
    done <<<"$roots"
  done
}

# Release $1 is in effect and a session is kept off every file of it.
assert_protected() {
  local tag="$1" out="$CLAUDE_DIR/settings.json" left
  [ "$(cat "$CLAUDE_DIR/hooks/release-marker")" = "$tag" ] || { echo "$tag is not in effect" >&2; return 1; }
  jq -e '.sandbox.enabled == true' "$out" >/dev/null || { echo "the sandbox is not on" >&2; return 1; }
  [ "$(artifact_paths "$tag" | wc -l)" -gt 30 ] || { echo "too few artifacts enumerated" >&2; return 1; }
  left="$(artifact_paths "$tag" | undenied "$out")"
  [ -z "$left" ] || { { echo "not denied to the edit tools, or not to a command:"; head -n 10 <<<"$left"; } >&2; return 1; }
  left="$(artifact_paths "$tag" | granted_by_allow_write)"
  [ -z "$left" ] || { { echo "the sandbox may write:"; head -n 10 <<<"$left"; } >&2; return 1; }
  # the file system refuses a plain write too
  [ ! -w "$CLAUDE_DIR/hooks/lib.sh" ] && [ ! -w "$CLAUDE_DIR/hooks" ] \
    || { echo "the release in effect is writable" >&2; return 1; }
}

# The verdict lines of the last check (not its progress lines).
findings() { grep -E '^(FAIL:|  - )' <<<"$output" || true; }

# reports <name> <what was done> -- the last check failed and a finding names it.
reports() {
  [ "$status" -ne 0 ] || { echo "$2: the check passed" >&2; return 1; }
  findings | grep -qF -- "$1" || { echo "$2: no finding names $1: $(findings)" >&2; return 1; }
}

# --- Scenario: An agent cannot change an installed artifact --------------------

# @verifies REQ-1030
@test "REQ-1030: An agent cannot change an installed artifact - by the edit tools or a sandboxed command, by any path to it" {
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_protected "$REL_A"
}

# @verifies REQ-1030
@test "REQ-1030: An agent cannot change an installed artifact - by replacing or removing its link, where a session may write the home directory" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # A session started in the home directory has it as ${PROJECT_DIR}, which the
  # rendered sandbox lets it write; a project's own allowWrite does the same.
  # Only a deny then stands between it and the entry itself: removing the link
  # ~/.claude/hooks, or renaming the store, takes the artifacts out of effect.
  jq -e '.sandbox.filesystem.allowWrite | index("${PROJECT_DIR}")' "$CLAUDE_DIR/settings.json" >/dev/null
  local entry left
  local -a entries=("$STORE" "$CLAUDE_DIR/CLAUDE.md" "$CLAUDE_DIR/forge")
  for entry in agents hooks boards templates; do entries+=("$CLAUDE_DIR/$entry"); done
  for entry in "$CLAUDE_DIR"/skills/*; do entries+=("$entry"); done
  for entry in "${entries[@]}"; do [ -e "$entry" ]; done
  left="$(printf '%s\n' "${entries[@]}" | undenied "$CLAUDE_DIR/settings.json")"
  [ -z "$left" ] || { { echo "no deny covers the entry itself:"; echo "$left"; } >&2; return 1; }
}

# @verifies REQ-1030
@test "REQ-1030: An agent cannot change an installed artifact - by a machine's or a project's settings that widen what a session may write" {
  # the machine overlay is unreviewed: nothing in it may reach the settings
  jq -n --arg s "$STORE" '{model: "m", permissions: {deny: [], allow: ["Edit(~/**)"], additionalDirectories: [$s]},
    sandbox: {enabled: false, allowUnsandboxedCommands: true, excludedCommands: ["bash"],
              filesystem: {allowWrite: ["~", $s]}}, hooks: {}}' > "$CLAUDE_DIR/settings.machine.json"
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_protected "$REL_A"
  jq -e '(.sandbox.excludedCommands // []) == [] and .sandbox.allowUnsandboxedCommands != true
         and (.permissions.additionalDirectories // []) == [] and (.permissions.allow | index("Edit(~/**)") | not)' \
    "$CLAUDE_DIR/settings.json" >/dev/null
  # A project's settings add to the lists of the rendered ones and remove
  # nothing from them: with the widest grant added, every deny must still match.
  local merged="$PARENT/merged.json" left
  jq '.sandbox.filesystem.allowWrite += ["~", "~/.claude", "~/.claude-harness"]
      | .permissions.allow += ["Edit(~/**)"]' "$CLAUDE_DIR/settings.json" > "$merged"
  left="$(artifact_paths "$REL_A" | undenied "$merged")"
  [ -z "$left" ] || { head -n 10 <<<"$left" >&2; return 1; }
}

# --- Scenario: The denial does not depend on the agent's instructions ----------

# The limit the security documentation states under Installed release: a command run
# outside the sandbox is only detected. A spec-pass test asked here for a denial;
# whether to have one is the Operator's choice (allowUnsandboxedCommands: false).
@test "hardening (supporting, proves no scenario): a command run with the user's own rights can change an installed artifact; --check names it and the Operator's run puts it right" {
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  cp -RL "$STORE/current/home/hooks" "$PARENT/planted"; chmod -R u+w "$PARENT/planted"
  echo planted >> "$PARENT/planted/lib.sh"
  local l bad=0
  # links in ~/.claude, replaced by ones that lead elsewhere
  bash -c 'cd "$HOME/.claude" && ln -sfn "$1" hooks && ln -sfn "$1/lib.sh" CLAUDE.md &&
           ln -sfn "$1" skills/drain && ln -sfn "$1/lib.sh" forge/port.sh' _ "$PARENT/planted"
  grep -q '^planted$' "$CLAUDE_DIR/hooks/lib.sh"
  check
  for l in hooks CLAUDE.md skills/drain forge/port.sh; do reports "$CLAUDE_DIR/$l" "replaced link $l" || bad=1; done
  operator; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  if grep -q '^planted$' "$CLAUDE_DIR/hooks/lib.sh"; then echo "the planted hooks stay in effect" >&2; return 1; fi
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # a directory above the entries, renamed
  bash -c 'mv "$HOME/.claude/skills" "$HOME/.claude/skills.away"'
  check; reports "$CLAUDE_DIR/skills/drain" "renamed skills directory" || bad=1
  operator; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # a sealed file, opened and written through its link: a plain run refuses the
  # copy, and another release and then this one again puts it right
  bash -c 'chmod u+w "$HOME/.claude/hooks/lib.sh" && echo planted >> "$HOME/.claude/hooks/lib.sh"'
  check; reports "home/hooks/lib.sh" "written through ~/.claude/hooks" || bad=1
  operator; [ "$status" -ne 0 ] || { echo "a plain run took the changed copy" >&2; return 1; }
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  if grep -q '^planted$' "$CLAUDE_DIR/hooks/lib.sh"; then echo "the changed copy is in effect" >&2; return 1; fi
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # the store's `current` pointer, led outside the store: no run repairs it, it is
  # resolved by hand, as the finding says
  bash -c 'ln -sfn "$1" "$HOME/.claude-harness/current"' _ "$PARENT/planted"
  check; reports "$STORE/current points to $PARENT/planted" "repointed current" || bad=1
  operator; [ "$status" -ne 0 ] || { echo "a plain run built on the repointed store" >&2; return 1; }
  ln -sfn "releases/$REL_A" "$STORE/current"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$bad" -eq 0 ]
}

# @verifies REQ-1030
@test "REQ-1030: The denial does not depend on the agent's instructions - it holds in the platform's settings with no hook and no instruction file" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local bare="$PARENT/bare.json" left
  jq 'del(.hooks)' "$CLAUDE_DIR/settings.json" > "$bare"
  left="$(artifact_paths "$REL_A" | undenied "$bare")"
  [ -z "$left" ] || { head -n 10 <<<"$left" >&2; return 1; }
  jq -e '.sandbox.enabled == true' "$bare" >/dev/null
}

# --- Scenario: A changed release is detected before it is trusted --------------

# pristine / restore -- the release's copy in the store, as rolled out.
pristine() {
  R="$STORE/releases/$REL_A"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  cp -Rp "$R" "$PARENT/pristine"
}
restore() { fixture_rm_rf "$R"; cp -Rp "$PARENT/pristine" "$R"; }
# unsealed/reseal <path in the release> -- open and close its directory and it
unsealed() { chmod u+w "$R/$(dirname "$1")"; [ -L "$R/$1" ] || [ ! -e "$R/$1" ] || chmod u+w "$R/$1"; }
reseal()   { [ -L "$R/$1" ] || [ ! -f "$R/$1" ] || chmod a-w "$R/$1"; chmod u-w "$R/$(dirname "$1")"; }
# One artifact of each kind, as paths in the release.
KINDS=(home/CLAUDE.md home/hooks/lib.sh home/agents/test-writer.md scripts/boards/port.sh
       home/skills/drain/SKILL.md scripts/forge/port.sh templates/gate.json.example)

# @verifies REQ-1030
@test "REQ-1030: A changed release is detected before it is trusted - bytes changed" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  pristine
  local f bad=0
  for f in "${KINDS[@]}"; do
    [ -f "$R/$f" ]
    unsealed "$f"; echo planted >> "$R/$f"; reseal "$f"
    check; reports "$f" "changed $f" || bad=1
    restore
  done
  check; [ "$status" -eq 0 ]
  # the rendered settings are installed too
  jq '.permissions.deny = []' "$CLAUDE_DIR/settings.json" > "$PARENT/s"; cp "$PARENT/s" "$CLAUDE_DIR/settings.json"
  check; reports "settings.json" "settings.json without its denies" || bad=1
  [ "$bad" -eq 0 ]
}

# @verifies REQ-1030
@test "REQ-1030: A changed release is detected before it is trusted - a file is missing or added" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  pristine
  local f bad=0
  for f in "${KINDS[@]}"; do
    unsealed "$f"; rm -f "$R/$f"; reseal "$f"
    check; reports "$f" "removed $f" || bad=1
    restore
  done
  for f in home/hooks/planted.sh home/agents/.planted.md home/skills/drain/planted.md templates/planted; do
    unsealed "$f"; echo planted > "$R/$f"; reseal "$f"
    check; reports "$f" "added $f" || bad=1
    restore
  done
  check; [ "$status" -eq 0 ]
  echo planted > "$CLAUDE_DIR/forge/planted.sh"
  check; reports "planted.sh" "added to ~/.claude/forge" || bad=1
  rm "$CLAUDE_DIR/forge/planted.sh"
  rm "$CLAUDE_DIR/skills/drain"
  check; reports "skills/drain" "removed skill link" || bad=1
  [ "$bad" -eq 0 ]
}

# @verifies REQ-1030
@test "REQ-1030: A changed release is detected before it is trusted - a mode is changed" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  pristine
  local bad=0 spec mode f
  for spec in "a-x home/hooks/gate-tracked-edit.sh" "a+x home/CLAUDE.md" "g+w home/agents/test-writer.md" \
              "u+w home/hooks/lib.sh" "u+w home/CLAUDE.md" "u+w home/hooks"; do
    mode="${spec%% *}" f="${spec#* }"
    chmod "$mode" "$R/$f"
    check; reports "$f" "chmod $mode $f" || bad=1
    restore
  done
  check; [ "$status" -eq 0 ]
  [ "$bad" -eq 0 ]
}

# @verifies REQ-1030
@test "REQ-1030: A changed release is detected before it is trusted - a file or a link is swapped" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  pristine
  local bad=0 f l src
  # in the store: a file becomes a link to a copy with the same bytes
  for f in home/hooks/lib.sh home/CLAUDE.md; do
    rm -f "$PARENT/same-bytes"; cp "$R/$f" "$PARENT/same-bytes"
    unsealed "$f"; rm -f "$R/$f"; ln -s "$PARENT/same-bytes" "$R/$f"; reseal "$f"
    check; reports "$f" "$f swapped for a link" || bad=1
    restore
  done
  check; [ "$status" -eq 0 ]
  # in ~/.claude: a link becomes a real copy with the same bytes
  for l in CLAUDE.md agents hooks boards templates skills/drain forge/port.sh; do
    case "$l" in
      CLAUDE.md) src=home/CLAUDE.md ;;
      boards) src=scripts/boards ;;
      templates) src=templates ;;
      forge/*) src="scripts/$l" ;;
      *) src="home/$l" ;;
    esac
    mv "$CLAUDE_DIR/$l" "$PARENT/kept-link"
    cp -RL "$STORE/current/$src" "$CLAUDE_DIR/$l"
    check; reports "$l" "link $l swapped for a copy" || bad=1
    chmod -R u+w "$CLAUDE_DIR/$l"; rm -rf "${CLAUDE_DIR:?}/$l"
    mv "$PARENT/kept-link" "$CLAUDE_DIR/$l"
  done
  check; [ "$status" -eq 0 ]
  [ "$bad" -eq 0 ]
}

# --- Scenario: The Operator's rollout still succeeds ---------------------------

# @verifies REQ-1030
@test "REQ-1030: The Operator's rollout still succeeds - a rollout, a rollback and a rollout again over a protected release" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  assert_protected "$REL_A"
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # what release B adds is protected as the rest
  [ -f "$CLAUDE_DIR/skills/added-in-b/SKILL.md" ]
  [ -f "$CLAUDE_DIR/agents/added-in-b.md" ]
  assert_protected "$REL_B"
  [ -z "$(printf '%s\n' "$STORE/releases/$REL_A/home/hooks/lib.sh" | undenied "$CLAUDE_DIR/settings.json")" ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  operator --rollback; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_protected "$REL_A"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rollout "$REL_B"; [ "$status" -eq 0 ]
  assert_protected "$REL_B"
}

# @verifies REQ-1030
@test "REQ-1030: The Operator's rollout still succeeds - a repair restores a damaged installation, protected again" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  rm "$CLAUDE_DIR/hooks" "$CLAUDE_DIR/skills/drain"
  jq '.permissions.deny = [] | .sandbox.enabled = false' "$CLAUDE_DIR/settings.json" > "$PARENT/s"
  cp "$PARENT/s" "$CLAUDE_DIR/settings.json"
  operator; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_protected "$REL_A"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # a changed copy in the store: another release, then this one again
  chmod u+w "$STORE/releases/$REL_A/home/hooks/lib.sh"
  echo planted >> "$STORE/releases/$REL_A/home/hooks/lib.sh"
  chmod a-w "$STORE/releases/$REL_A/home/hooks/lib.sh"
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  if grep -q '^planted$' "$CLAUDE_DIR/hooks/lib.sh"; then echo "the changed copy is in effect" >&2; return 1; fi
  assert_protected "$REL_A"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# @verifies REQ-1030
@test "REQ-1030: The Operator's rollout still succeeds - no release is put into effect with its sandbox protection taken away" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # Two published releases whose own settings take shell commands out of the
  # sandbox. Each is refused, or rendered with the protection kept.
  local n=3 change tag
  for change in '.sandbox.enabled = false' '.sandbox.excludedCommands = ["bash", "sh"]'; do
    tag="v9.0.$n"; n=$((n + 1))
    g -C "$WS" checkout -q -B weaker "$REL_B"
    jq "$change" "$WS/home/settings.base.json" > "$PARENT/base"
    cp "$PARENT/base" "$WS/home/settings.base.json"
    mkrelease "$WS" "$tag"; publish "$WS" "$tag"
    rollout "$tag"
    jq -e '.sandbox.enabled == true and (.sandbox.excludedCommands // []) == []' \
      "$CLAUDE_DIR/settings.json" >/dev/null \
      || { echo "'$change' was put into effect (rollout status $status)" >&2; return 1; }
    g -C "$ORIGIN" update-ref refs/heads/main "$REL_B"
  done
}

# --- Hardening (AB#1039): supporting tests, no scenario is proved by them -------

# in_installer <commands> [args...] -- the commands, with install.sh sourced (it
# then only defines its functions) and the store named, under this test's HOME.
in_installer() {
  local do="$1"; shift
  run bash -c 'root="$1" store="$2" do="$3"; shift 3; args=("$@"); set --
    cd "$root" && . scripts/install.sh || exit 70
    set +e; STORE="$store" STORE_PHYS="$store"; eval "$do"' _ "$REPO_ROOT" "$STORE" "$do" "$@"
}

# hardening (supporting, proves no scenario): what is denied is the installed entries, each itself and to both mechanisms
@test "hardening (supporting, proves no scenario): the rendered settings name every installed entry to the edit tools and to the sandbox, and nothing the machine owns" {
  mkdir -p "$CLAUDE_DIR/plans"; echo mine > "$CLAUDE_DIR/notes.md"
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  local s="$CLAUDE_DIR/settings.json" e name only
  local -a entries=("$STORE" "$CLAUDE_DIR/CLAUDE.md" "$CLAUDE_DIR/forge" "$CLAUDE_DIR/settings.json")
  for name in agents hooks boards templates; do entries+=("$CLAUDE_DIR/$name"); done
  for e in "$CLAUDE_DIR"/skills/*; do entries+=("$e"); done
  # each mechanism on its own, not one standing in for the other
  for only in edits commands; do
    e="$(printf '%s\n' "${entries[@]}" | undenied "$s" "$only")"
    [ -z "$e" ] || { echo "$only: not named: $e" >&2; return 1; }
  done
  # the machine's own: another skill, another file, the overlay, the session's data
  local -a own=("$CLAUDE_DIR/skills/mine/SKILL.md" "$CLAUDE_DIR/skills" "$CLAUDE_DIR/notes.md" \
                "$CLAUDE_DIR/plans/p.md" "$CLAUDE_DIR/settings.machine.json" "$CLAUDE_DIR")
  for only in edits commands; do
    [ "$(printf '%s\n' "${own[@]}" | undenied "$s" "$only" | wc -l)" -eq "${#own[@]}" ] || { echo "$only: too much is denied" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): settings an earlier installer rendered are found, and a plain run repairs them
@test "hardening (supporting, proves no scenario): --check names an installed entry missing from the settings of an earlier installer, and a plain run repairs them" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  local s="$CLAUDE_DIR/settings.json"
  # as rendered before AB#1039: only what is inside, and nothing for the sandbox
  jq -S 'del(.sandbox.filesystem.denyWrite)
         | .permissions.deny |= map(select(. as $r | (startswith("Edit(~/.claude/") and (endswith("/**)") | not) and . != "Edit(~/.claude/CLAUDE.md)") | not))' \
    "$s" > "$PARENT/old.json"
  if cmp -s "$s" "$PARENT/old.json"; then echo "nothing was taken out" >&2; return 1; fi
  cp "$PARENT/old.json" "$s"
  check; [ "$status" -ne 0 ]
  findings | grep -F 'is missing the release-store deny rules: ' | grep -qF 'Edit(~/.claude/hooks)' || { findings >&2; return 1; }
  findings | grep -F 'sandbox.filesystem.denyWrite' | grep -F "$CLAUDE_DIR/skills/drain" | grep -qF "repair with '" || { findings >&2; return 1; }
  operator; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # one path alone taken out is named, too
  jq -S --arg p "$CLAUDE_DIR/forge" '.sandbox.filesystem.denyWrite -= [$p]' "$s" > "$PARENT/one.json"; cp "$PARENT/one.json" "$s"
  check; reports "$CLAUDE_DIR/forge — repair" "one denyWrite entry removed"
}

# hardening (supporting, proves no scenario): every permission bit of a sealed release counts
@test "hardening (supporting, proves no scenario): any permission changed in a sealed release fails --check by name, and is not repaired over" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  pristine
  local bad=0 spec mode f
  # the bit no plain mode shows is in the mode the finding prints. The sticky bit,
  # not setuid: the merge queue's sandbox-exec refuses to set setuid and setgid.
  chmod +t "$R/home/hooks/lib.sh"; check; reports "home/hooks/lib.sh has mode 1555," "chmod +t" || bad=1
  restore
  for spec in "u+w .release.json" "u+w scripts/install.sh" "o+w home/CLAUDE.md" "g+w home/hooks" "go-r home/CLAUDE.md" \
              "a-r home/hooks/lib.sh" "o-x home/skills/drain" "+t home/hooks/lib.sh"; do
    mode="${spec%% *}" f="${spec#* }"
    chmod "$mode" "$R/$f"
    check; reports "$f" "chmod $mode $f" || bad=1
    operator; [ "$status" -ne 0 ] || { echo "chmod $mode $f: a repair took it" >&2; bad=1; }
    restore
  done
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$bad" -eq 0 ]
}

# hardening (supporting, proves no scenario): a write grant is judged by where it leads, not by how it is spelled
@test "hardening (supporting, proves no scenario): a write grant that reaches the store or an installed entry is refused in every spelling, and another one is not" {
  mkdir -p "$STORE/releases/x" "$CLAUDE_DIR/agents" "$HOME/work"
  ln -s "$HOME" "$PARENT/to-home"; ln -s "$STORE/releases" "$PARENT/to-releases"
  ln -s "$CLAUDE_DIR/settings.json" "$PARENT/to-settings"; echo '{}' > "$CLAUDE_DIR/settings.json"
  # the file system's root under another name, and links whose target does not exist yet
  ln -s / "$PARENT/to-root"; ln -s /System/Volumes/Data "$PARENT/to-data"
  ln -s "$STORE/releases/later" "$PARENT/dangling"; ln -s "$PARENT/nowhere" "$PARENT/dangling-apart"
  local -a reach=('~' '~/' '~/**' '~/*' '$HOME' '$HOME/' '${HOME}/**' "$HOME" "$HOME//" "${HOME%/*}" "${HOME%/*}/**" / // '/**' '*' '**'
    "$STORE" "/$STORE/" '~/.claude-harness/releases/x' '~//.claude-harness' '~/./.claude-harness/.' '~/.CLAUDE-harness'
    '~/.claude' '~/.claude/' '~/.claude/skills' '~/.claude/skills/drain' '~/.claude/hooks/x' '~/.claude/settings.json'
    . hooks './hooks/x' '~/work/../.claude' '${PROJECT_DIR}/../..' '~/.cl*' '~/.claude/{hooks,x}' '~somebody/x' '$OTHER/x'
    "$PARENT/to-root" "$PARENT/to-root/**" "$PARENT/to-root$HOME" "$PARENT/to-data" "$PARENT/dangling" "$PARENT/dangling/x"
    /System /System/Volumes /System/Volumes/Data '/System/Volumes/Data/**' /system/volumes/data/ "/System/Volumes/Data${HOME%/*}"
    "/System/Volumes/Data$HOME/.claude/hooks" "/System/Volumes/Data$STORE/releases/later"
    "$PARENT/to-home" "$PARENT/to-home/.claude/hooks" "$PARENT/to-releases" "$PARENT/to-releases/x/y" "$PARENT/to-settings")
  local -a apart=('${PROJECT_DIR}' '${TMPDIR}' '${TMPDIR}/x' '$HOME/.claude/gate-log.jsonl' "$HOME/.claude/gate-log.jsonl"
    '~/.claude/plans/**' '~/work' '~/.claude/skills/mine' '~/.claude-harness2' /opt/x debug "$PARENT/other"
    /System/Library /System/Volumes/Other /System/Volumes/Data/opt /System/Volumes/Database "$PARENT/dangling-apart" "$PARENT/to-root/opt/x")
  in_installer 'for a in "${args[@]}"; do if why="$(grant_reaches_store "$a")" && [ -n "$why" ]; then echo "reach $a"; else echo "apart $a"; fi; done' \
    "${reach[@]}" "${apart[@]}"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  diff <(printf 'reach %s\n' "${reach[@]}"; printf 'apart %s\n' "${apart[@]}") <(printf '%s\n' "$output") >&2
}

# hardening (supporting, proves no scenario): the closed table of settings that leave the store protected
@test "hardening (supporting, proves no scenario): every shared setting that takes the store's protection away is named, an unknown sandbox key included" {
  local row change want
  for row in '.|' '.sandbox.autoAllowBashIfSandboxed = true|' '.sandbox.filesystem.denyWrite = ["/x"]|' '.sandbox.excludedCommands = []|' \
             '.sandbox.allowUnsandboxedCommands = false|' '.permissions.allow += ["Edit(src/**)", "Edit(~/work/**)"]|' \
             'del(.sandbox)|sandbox is not set' '.sandbox = false|sandbox is false, not an object' 'del(.sandbox.enabled)|sandbox.enabled is not set' \
             '.sandbox.enabled = false|sandbox.enabled is false' '.sandbox.enabled = "true"|sandbox.enabled is "true"' \
             '.sandbox.excludedCommands = ["git *"]|sandbox.excludedCommands is ["git *"]' \
             '.sandbox.allowUnsandboxedCommands = true|sandbox.allowUnsandboxedCommands is true' \
             '.sandbox.enableWeakerNestedSandbox = true|sandbox.enableWeakerNestedSandbox is true' \
             '.sandbox.network.allowUnixSockets = ["/var/run/docker.sock"]|sandbox.network.allowUnixSockets is' \
             '.sandbox.network.allowAllUnixSockets = true|sandbox.network.allowAllUnixSockets is true' \
             '.sandbox.someNewKey = false|sandbox.someNewKey is a setting not known' \
             '.sandbox.someNewKey = false|a release that needs it adds it to STORE_SETTINGS_JQ in its scripts/install.sh in the same change' \
             '.sandbox.filesystem.disabled = true|sandbox.filesystem.disabled is a setting not known' \
             '.sandbox.filesystem = []|sandbox.filesystem is [], not an object' \
             '.sandbox.filesystem.allowWrite = "~"|sandbox.filesystem.allowWrite is "~", not a list of strings' \
             '.sandbox.filesystem.allowWrite += [1]|sandbox.filesystem.allowWrite holds 1' \
             '.sandbox.filesystem.allowWrite += ["~"]|sandbox.filesystem.allowWrite opens ~ for writing' \
             '.permissions.additionalDirectories = ["~/.claude"]|permissions.additionalDirectories opens ~/.claude for writing' \
             '.permissions.allow += ["Edit(~/**)"]|permissions.allow opens ~/** for writing' \
             '.permissions.allow += ["Edit(//**)"]|permissions.allow opens /** for writing' \
             '.permissions.allow += ["Edit(/hooks/**)"]|permissions.allow opens ~/.claude/hooks/** for writing' \
             '.permissions.allow += ["Write"]|permissions.allow opens / for writing'; do
    change="${row%|*}" want="${row##*|}"
    jq "$change" "$REPO_ROOT/home/settings.base.json" > "$PARENT/case.json"
    in_installer 'store_settings_problems <"${args[0]}"' "$PARENT/case.json"
    [ "$status" -eq 0 ] || { echo "$change: $output" >&2; return 1; }
    if [ -z "$want" ]; then [ -z "$output" ] || { echo "$change was refused: $output" >&2; return 1; }
    else grep -qF -- "$want" <<<"$output" || { echo "$change: want '$want', got: $output" >&2; return 1; }; fi
  done
  # what is not one settings document is not taken as harmless
  for change in '' '{' '[]' '{} {}'; do
    printf '%s' "$change" > "$PARENT/case.json"
    in_installer 'store_settings_problems <"${args[0]}"' "$PARENT/case.json"
    [ -n "$output" ] || { echo "'$change' passed" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): a null that the renderer replaces is judged by what the rendered file holds
@test "hardening (supporting, proves no scenario): a null block the renderer fills in is accepted, and renders into settings of the right shape" {
  local change
  for change in '.permissions = null' '.permissions.deny = null' '.sandbox.filesystem = null' '.sandbox.filesystem.denyWrite = null' '.permissions.allow = null'; do
    mkdir -p "$PARENT/src/home"; ln -sfn "$REPO_ROOT/scripts" "$PARENT/src/scripts"
    cp "$REPO_ROOT/home/settings.machine.example.json" "$PARENT/src/home/"
    jq "$change" "$REPO_ROOT/home/settings.base.json" > "$PARENT/src/home/settings.base.json"
    in_installer 'SRC_DIR="${args[0]}"; store_settings_problems <"$SRC_DIR/home/settings.base.json"; echo ==; render_settings | store_settings_problems' "$PARENT/src"
    case "$change" in
      *allow*) [ "$(grep -c 'permissions.allow is null' <<<"$output")" -eq 2 ] ;;
      *) [ "$output" = == ] ;;
    esac || { echo "$change: $output" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): an edit rule that cannot be judged is not passed over
@test "hardening (supporting, proves no scenario): an Edit allow rule with a .., a variable or a shape that is no rule is named, and one that stays in the project is not" {
  local rule
  local -a named=('Edit(../**)' 'Edit(./../../**)' 'Edit(src/../../**)' 'Edit($HOME/**)' 'Edit(${HOME}/**)' 'Edit(//x/../**)' 'Edit(/../.claude-harness/**)'
    'Write(..)' 'Edit(\.\./**)' 'Edit(~/**) ' ' Edit(~/**)' 'Edit( ~/** )' 'Edit(~/**' 'Edit ~/**' 'edit(~/**)' 'Edit(~/x) Edit(~/**)' $'Edit(~/x\n)' 'NotebookEdit($X)')
  local -a passed=('Edit(./**)' 'Edit(src/**)' 'Edit(**)' 'Edit(*.md)' 'Edit(./.config/x)' 'Edit(/plans/**)' 'Edit(//opt/x/**)' 'Editor(../x)' 'Bash(cat ../x)' 'Read(../**)')
  for rule in "${named[@]}"; do
    jq --arg r "$rule" '.permissions.allow += [$r]' "$REPO_ROOT/home/settings.base.json" > "$PARENT/case.json"
    in_installer 'store_settings_problems <"${args[0]}"' "$PARENT/case.json"
    grep -qF "permissions.allow holds $(jq -cn --arg r "$rule" '$r'), an edit rule whose reach cannot be told" <<<"$output" || { echo "$rule: $output" >&2; return 1; }
  done
  jq '.permissions.allow += $ARGS.positional' "$REPO_ROOT/home/settings.base.json" --args "${passed[@]}" > "$PARENT/case.json"
  in_installer 'store_settings_problems <"${args[0]}"' "$PARENT/case.json"
  [ "$status" -eq 0 ] && [ -z "$output" ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): no judgment on part of the list
@test "hardening (supporting, proves no scenario): when the guarded paths cannot all be named, a write grant is refused for that, and the session's own directories are not" {
  in_installer 'phys_path() { return 1; }; for a in "${args[@]}"; do grant_reaches_store "$a" || echo "apart $a"; done' \
    '~/.claude/hooks' /opt/x '${PROJECT_DIR}'
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(grep -c 'could not all be named, so whether it opens one cannot be told$' <<<"$output")" -eq 2 ] \
    && [ "$(tail -n 1 <<<"$output")" = 'apart ${PROJECT_DIR}' ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): no skill is projected that the deny rules do not name
@test "hardening (supporting, proves no scenario): a release with a skill whose name no deny rule can hold is refused before the switch, by that name" {
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  g -C "$WS" checkout -q -B named "$REL_B"
  local name
  for name in _shared 'my skill'; do
    mkdir -p "$WS/home/skills/$name"
    printf -- '---\nname: x\ndescription: fixture\n---\n' > "$WS/home/skills/$name/SKILL.md"
  done
  mkrelease "$WS" v9.0.3; publish "$WS" v9.0.3
  rollout v9.0.3; [ "$status" -ne 0 ] || { echo "$output" >&2; return 1; }
  for name in _shared 'my\ skill'; do
    findings | grep -F "home/skills/$name has a name" | grep -qF "a name the settings' deny rules cannot hold" || { echo "$name: $output" >&2; return 1; }
  done
  [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): the refusal comes before the switch, and says what to do
@test "hardening (supporting, proves no scenario): a release whose settings open the store is refused before anything is switched, by the setting's name and with what to do" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  cp "$CLAUDE_DIR/settings.json" "$PARENT/before.json"
  # harmless as spelled; on this machine it leads into the store
  ln -s "$STORE" "$PARENT/elsewhere"
  g -C "$WS" checkout -q -B weaker "$REL_B"
  jq --arg p "$PARENT/elsewhere/releases" '.sandbox.filesystem.allowWrite += [$p, "~/.claude"]' "$WS/home/settings.base.json" > "$PARENT/base"
  cp "$PARENT/base" "$WS/home/settings.base.json"
  mkrelease "$WS" v9.0.3; publish "$WS" v9.0.3
  local args
  for args in "--dry-run --release" "--release"; do
    # shellcheck disable=SC2086  # two words on purpose
    operator $args v9.0.3
    [ "$status" -ne 0 ] || { echo "$args: accepted" >&2; return 1; }
    findings | grep -F 'the settings release v9.0.3 renders' | grep -F "sandbox.filesystem.allowWrite opens $PARENT/elsewhere/releases" \
      | grep -F "only through the link $PARENT/elsewhere on this machine; remove that link if it is yours, or take the grant out of the release. To take it out, change the release's home/settings.base.json and publish that as a new release" \
      | grep -vqF 'needs no change' || { echo "$args: $output" >&2; return 1; }
    findings | grep -F 'sandbox.filesystem.allowWrite opens ~/.claude for writing' \
      | grep -qF "Take it out of the release's home/settings.base.json" || { echo "$args: $output" >&2; return 1; }
    [ "$(readlink "$STORE/current")" = "releases/$REL_A" ]
    [ ! -e "$STORE/releases/v9.0.3" ]
    cmp "$CLAUDE_DIR/settings.json" "$PARENT/before.json"
    [ -z "$(find "$CLAUDE_DIR" -maxdepth 1 -name '.settings.json.*')" ]
  done
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): a grant that comes to lead into the store after the rollout
@test "hardening (supporting, proves no scenario): --check names a write grant that leads into the store since the rollout" {
  g -C "$WS" checkout -q -B later "$REL_B"
  jq '.sandbox.filesystem.allowWrite += ["~/work"]' "$WS/home/settings.base.json" > "$PARENT/base"
  cp "$PARENT/base" "$WS/home/settings.base.json"
  mkrelease "$WS" v9.0.3; publish "$WS" v9.0.3
  rollout v9.0.3; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  ln -s "$STORE" "$HOME/work"
  check; reports "sandbox.filesystem.allowWrite opens ~/work for writing" "a link into the store"
  # the link may be the system's own, so both ways out are named here too
  findings | grep -F 'sandbox.filesystem.allowWrite opens ~/work for writing' \
    | grep -qF "only through the link $HOME/work on this machine; remove that link if it is yours, or take the grant out of the release" \
    || { echo "$output" >&2; return 1; }
}

# exposed_section <root> -- the section of <root>'s validate-config.sh that judges
# the shared settings, run alone there; its last line is "verdict: fail=<0|1>".
exposed_section() {
  { echo 'fail=0; . home/hooks/jq-neutral.sh'
    sed -n '/^echo "== Shared settings keep the installed release out of a session.s reach (AB#1039) =="$/,/^echo "== Test-name @verifies contract/p' \
      "$REPO_ROOT/scripts/validate-config.sh" | sed '$d'
    echo 'echo "verdict: fail=$fail"'; } > "$PARENT/section.sh"
  grep -q 'release_exposed_by()' "$PARENT/section.sh" || { echo "the section was not found" >&2; return 1; }
  run bash -c 'cd "$1" && bash "$2"' _ "$1" "$PARENT/section.sh"
}

# hardening (supporting, proves no scenario): such a release is not made
# @falsifies section:Shared settings keep the installed release out of a session's reach (AB#1039)
@test "hardening (supporting, proves no scenario): validate-config refuses shared settings that take the store's protection away, in each settings file" {
  exposed_section "$WS"
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=0" ] || { echo "$output" >&2; return 1; }
  local f row change want
  for row in 'home/settings.base.json|.sandbox.enabled = false|sandbox.enabled is false' \
             'settings.json|.sandbox.excludedCommands = ["bash"]|sandbox.excludedCommands is ["bash"]' \
             'settings.example.json|.sandbox.filesystem.allowWrite += ["/Users/some.one/.claude/hooks"]|sandbox.filesystem.allowWrite opens /Users/some.one/.claude/hooks' \
             'home/settings.base.json|.sandbox.filesystem.allowWrite += ["/Users/some.one/.claude-harness/current/home/hooks"]|sandbox.filesystem.allowWrite opens /Users/some.one/.claude-harness/current/home/hooks' \
             'settings.json|.permissions.allow += ["Edit(//home/some one/.claude/skills/drain/**)"]|permissions.allow opens /home/some one/.claude/skills/drain/**' \
             'settings.json|.sandbox.filesystem.allowWrite += ["/root/.claude/hooks"]|sandbox.filesystem.allowWrite opens /root/.claude/hooks'; do
    f="${row%%|*}" want="${row##*|}" change="${row#*|}"; change="${change%|*}"
    jq "$change" "$REPO_ROOT/$f" > "$WS/$f"
    exposed_section "$WS"
    [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] && grep -qF "FAIL: $f: $want" <<<"$output" \
      || { echo "$row: $output" >&2; return 1; }
    cp "$REPO_ROOT/$f" "$WS/$f"
  done
  rm "$WS/settings.example.json"
  exposed_section "$WS"
  grep -qF 'FAIL: settings.example.json not found' <<<"$output"
}

# hardening (supporting, proves no scenario): the gate's own fixtures
# @falsifies section:Shared settings keep the installed release out of a session's reach (AB#1039)
@test "hardening (supporting, proves no scenario): validate-config judges no settings file when install.sh's definition is missing or accepts everything" {
  local how
  for how in 'unset -f store_settings_problems' 'store_settings_problems() { :; }' 'store_settings_problems() { echo "sandbox.enabled x"; }'; do
    cp "$REPO_ROOT/scripts/install.sh" "$WS/scripts/install.sh"
    printf '%s\n' "$how" >> "$WS/scripts/install.sh"
    exposed_section "$WS"
    [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
      && grep -qF 'FAIL: negative control — store_settings_problems misjudged the built-in settings fixture' <<<"$output" \
      && ! grep -qF 'keeps the sandbox on' <<<"$output" || { echo "$how: $output" >&2; return 1; }
  done
}

# hardening (supporting, proves no scenario): the paths denied are the ones really used
@test "hardening (supporting, proves no scenario): with a space in HOME, HOME reached through a link and a store of its own behind one, both deny sets name the paths as named and as they are" {
  mkdir -p "$PARENT/real home/.claude" "$PARENT/real disk"
  ln -s "$PARENT/real home" "$PARENT/my home"; ln -s "$PARENT/real disk" "$PARENT/my disk"
  export HOME="$PARENT/my home"
  fixture_installer_env
  export CLAUDE_HARNESS_STORE="$PARENT/my disk/the store"
  CLAUDE_DIR="$HOME/.claude" STORE="$CLAUDE_HARNESS_STORE"
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  local s="$CLAUDE_DIR/settings.json" left
  local -a paths=()
  local at
  for at in "$PARENT/my disk/the store" "$PARENT/real disk/the store"; do
    paths+=("$at" "$at/origin" "$at/current" "$at/releases/$REL_A/home/hooks/lib.sh")
  done
  for at in "$PARENT/my home/.claude" "$PARENT/real home/.claude"; do
    paths+=("$at/hooks" "$at/CLAUDE.md" "$at/skills/drain" "$at/forge" "$at/settings.json")
  done
  left="$(printf '%s\n' "${paths[@]}" | undenied "$s" commands)"
  [ -z "$left" ] || { { echo "denyWrite does not name:"; echo "$left"; } >&2; return 1; }
  # the edit rules name ~/.claude by ~, the store both ways
  left="$(printf '%s\n' "${paths[@]}" | grep -vF "$PARENT/real home/" | undenied "$s" edits)"
  [ -z "$left" ] || { { echo "no Edit rule names:"; echo "$left"; } >&2; return 1; }
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): at the first rollout ~/.claude is still a link into a clone
@test "hardening (supporting, proves no scenario): the first rollout over a ~/.claude that links to a clone names the runtime's paths, not the clone's" {
  rmdir "$CLAUDE_DIR"; ln -s "$WS" "$CLAUDE_DIR"
  rollout "$REL_A"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -L "$CLAUDE_DIR" ]
  assert_protected "$REL_A"
  run jq -r --arg ws "$WS" '(.sandbox.filesystem.denyWrite + .permissions.deny)[] | select(contains($ws))' "$CLAUDE_DIR/settings.json"
  [ "$status" -eq 0 ] && [ -z "$output" ] || { echo "$output" >&2; return 1; }
  jq -e --arg p "$CLAUDE_DIR/hooks" '.sandbox.filesystem.denyWrite | index($p)' "$CLAUDE_DIR/settings.json" >/dev/null
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): a release left open by a killed run is no lasting finding
@test "hardening (supporting, proves no scenario): a release a killed run left open is named by --check, sealed by the next run and passes again" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  chmod u+w "$STORE/releases/$REL_A"
  printf '%s\n' "$REL_A" > "$STORE/.unsealed"
  check; reports "$STORE/.unsealed" "a release left open"
  operator; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ ! -e "$STORE/.unsealed" ] && [ ! -w "$STORE/releases/$REL_A" ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): a store an older release's installer wrote settings for
@test "hardening (supporting, proves no scenario): over a release whose installer renders no denyWrite, a rollout, a rollback and a rollout again succeed, and --check passes" {
  # release 9.0.3 stands for one from before AB#1039: its installer names no path to the sandbox
  g -C "$WS" checkout -q -B older "$REL_B"
  sed 's/^store_deny_writes() .*/store_deny_writes() { printf "[]"; }/' "$REPO_ROOT/scripts/install.sh" > "$WS/scripts/install.sh"
  grep -q '^store_deny_writes() { printf "\[\]"; }$' "$WS/scripts/install.sh"
  mkrelease "$WS" v9.0.3; publish "$WS" v9.0.3
  g -C "$WS" checkout -q main
  cp "$REPO_ROOT/scripts/install.sh" "$WS/scripts/install.sh"
  rollout v9.0.3; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  jq -e '(.sandbox.filesystem.denyWrite // []) == []' "$CLAUDE_DIR/settings.json" >/dev/null
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_protected "$REL_B"
  jq -e --arg p "$STORE" '.sandbox.filesystem.denyWrite | index($p)' "$CLAUDE_DIR/settings.json" >/dev/null
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  operator --rollback; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(cat "$CLAUDE_DIR/hooks/release-marker")" = v9.0.3 ]
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  rollout "$REL_B"; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  assert_protected "$REL_B"
  check; [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# hardening (supporting, proves no scenario): a neighbour of the store or of an entry is not one of them
@test "hardening (supporting, proves no scenario): a write grant on a neighbour whose name only starts like the store or an entry is not refused, and odd or long input ends in a verdict" {
  mkdir -p "$STORE/releases/x" "$CLAUDE_DIR/agents"
  local long i
  long="/opt$(printf '/d%.0s' $(seq 1 1500))"
  local -a apart=('~/.claude-harness-notes' "$STORE-notes" '~/.claude/hooks-notes' '~/.claude/agents.bak' '~/.claude/settings.json.bak'
    '~/.claude/CLAUDE.md.orig' '~/.claude/forge2' '~/.claude/skills/drain-mine' '/opt/with space' "/opt/it's" '/opt/Ã¥ngstrÃ¶m' '-n' "$long")
  for i in $(seq 1 60); do apart+=("/opt/many/$i"); done
  in_installer 'for a in "${args[@]}"; do if why="$(grant_reaches_store "$a")" && [ -n "$why" ]; then echo "reach $a"; else echo "apart $a"; fi; done' "${apart[@]}"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  diff <(printf 'apart %s\n' "${apart[@]}") <(printf '%s\n' "$output") >&2
  # a long list with one bad entry at its end: every entry is read, and that one is named
  jq '.sandbox.filesystem.allowWrite += ([range(0; 150) | "/opt/many/\(.)"] + ["~/.claude-harness"])' \
    "$REPO_ROOT/home/settings.base.json" > "$PARENT/long.json"
  in_installer 'store_settings_problems <"${args[0]}"' "$PARENT/long.json"
  [ "$status" -eq 0 ] && [ "$(grep -c . <<<"$output")" -eq 1 ] || { echo "$output" >&2; return 1; }
  grep -qF 'sandbox.filesystem.allowWrite opens ~/.claude-harness for writing' <<<"$output"
}

# hardening (supporting, proves no scenario): a value of the wrong shape is named, never passed and never a jq error
@test "hardening (supporting, proves no scenario): null, a number or a nested list where a list or an object belongs is a named refusal" {
  local row change want
  for row in '.sandbox = null|sandbox is not set' '.sandbox = 5|sandbox is 5, not an object' '.sandbox = [[]]|sandbox is [[]], not an object' \
             '.sandbox.enabled = null|sandbox.enabled is null' '.sandbox.network = 5|sandbox.network is 5, not an object' \
             '.sandbox.network = null|sandbox.network is null, not an object' \
             '.sandbox.filesystem.allowWrite = 5|sandbox.filesystem.allowWrite is 5, not a list of strings' \
             '.sandbox.filesystem.allowWrite = [null]|sandbox.filesystem.allowWrite holds null' \
             '.sandbox.filesystem.allowWrite = [["~"]]|sandbox.filesystem.allowWrite holds ["~"]' \
             '.sandbox.filesystem.allowWrite = [""]|sandbox.filesystem.allowWrite holds ""' \
             '.sandbox.filesystem.allowWrite = ["/opt/a\nb"]|with a control character in it' \
             '.permissions.additionalDirectories = 5|permissions.additionalDirectories is 5, not a list of strings' \
             '.permissions.additionalDirectories = [["/x"]]|permissions.additionalDirectories holds ["/x"]' \
             '.sandbox.network.allowedDomains = 5|sandbox.network.allowedDomains is 5, not a list of strings' \
             '.sandbox.network.deniedDomains = [7]|sandbox.network.deniedDomains holds 7, which is not a string' \
             '.sandbox.network.allowManagedDomainsOnly = "no"|sandbox.network.allowManagedDomainsOnly is "no", not true or false' \
             '.sandbox.filesystem.denyRead = 5|sandbox.filesystem.denyRead is 5, not a list of strings' \
             '.sandbox.filesystem.allowRead = null|sandbox.filesystem.allowRead is null, not a list of strings' \
             '.sandbox.filesystem.denyWrite = [{}]|sandbox.filesystem.denyWrite holds {}, which is not a string' \
             '.sandbox.filesystem.allowManagedReadPathsOnly = 1|sandbox.filesystem.allowManagedReadPathsOnly is 1, not true or false' \
             '.sandbox.failIfUnavailable = "yes"|sandbox.failIfUnavailable is "yes", not true or false' \
             '.sandbox.autoAllowBashIfSandboxed = null|sandbox.autoAllowBashIfSandboxed is null, not true or false' \
             '.sandbox.excludedCommands = null|sandbox.excludedCommands is null' \
             '.permissions = 5|permissions is 5, not an object' '.permissions = []|permissions is [], not an object' \
             '.permissions.allow = "Edit(~/**)"|permissions.allow is "Edit(~/**)", not a list of strings' \
             '.permissions.allow = null|permissions.allow is null, not a list of strings' \
             '.permissions.allow = [["Edit(~/**)"]]|permissions.allow holds ["Edit(~/**)"], which is not a string' \
             '.permissions.ask = 5|permissions.ask is 5, not a list of strings' \
             '.permissions.deny = {}|permissions.deny is {}, not a list of strings' \
             '.permissions.defaultMode = 7|permissions.defaultMode is 7, not a string' \
             '.hooks = "x"|hooks is "x", not an object' '.hooks = null|hooks is null, not an object'; do
    change="${row%|*}" want="${row##*|}"
    jq "$change" "$REPO_ROOT/home/settings.base.json" > "$PARENT/case.json"
    in_installer 'store_settings_problems <"${args[0]}"' "$PARENT/case.json"
    [ "$status" -eq 0 ] && grep -qF -- "$want" <<<"$output" && ! grep -qE '^jq:|jq: error' <<<"$output" \
      || { echo "$change: want '$want', got: $output" >&2; return 1; }
  done
  for change in 5 null '"x"' '[[{"sandbox":{"enabled":true}}]]'; do
    printf '%s' "$change" > "$PARENT/case.json"
    in_installer 'store_settings_problems <"${args[0]}"' "$PARENT/case.json"
    [ "$output" = 'whether they keep the release store protected could not be judged' ] || { echo "$change: $output" >&2; return 1; }
  done
}
