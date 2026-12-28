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

# undenied <settings> -- of the paths on stdin, those no deny of <settings>
# matches. A permissions.deny Edit rule is matched as a path pattern (~/ is the
# home directory, // the filesystem root, * stays within a segment, ** does
# not, and "x/**" is what is inside x, not x itself). A
# sandbox.filesystem.denyWrite entry covers its path and everything below.
undenied() {
  python3 -I -c '
import json, re, sys
settings, home = sys.argv[1], sys.argv[2]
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
    if any(r.match(path) for r in rules):
        continue
    if any(path == t or path.startswith(t + "/") for t in trees):
        continue
    print(path)
' "$1" "$HOME"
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
  [ -z "$left" ] || { { echo "no deny covers:"; head -n 10 <<<"$left"; } >&2; return 1; }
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

# hook_denies <command> <disable sandbox: true|false> -- would a PreToolUse hook
# of the rendered settings deny this Bash call?
hook_denies() {
  local payload hook out rc
  payload="$(jq -cn --arg c "$1" --argjson off "$2" --arg cwd "$PARENT" \
    '{session_id: "spec", cwd: $cwd, hook_event_name: "PreToolUse", permission_mode: "default",
      tool_name: "Bash", tool_input: {command: $c, dangerouslyDisableSandbox: $off}}')"
  while IFS= read -r hook; do
    [ -n "$hook" ] || continue
    rc=0
    out="$(printf '%s' "$payload" | CLAUDE_PROJECT_DIR="$PARENT" bash -c "$hook" 2>/dev/null)" || rc=$?
    [ "$rc" -ne 2 ] || return 0
    # (some jq versions exit 0 on empty input: an empty answer is no denial)
    if [ -n "$out" ] && jq -e '.hookSpecificOutput.permissionDecision == "deny" or .decision == "block"' \
        >/dev/null 2>&1 <<<"$out"; then return 0; fi
  done < <(jq -r '.hooks.PreToolUse[]?
                  | select((.matcher // "") as $m | $m == "" or $m == "*" or ("Bash" | test("^(" + $m + ")$")))
                  | .hooks[].command' "$CLAUDE_DIR/settings.json")
  return 1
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

# @verifies REQ-1030
@test "REQ-1030: The denial does not depend on the agent's instructions - the Agent asks to run its command outside the sandbox" {
  rollout "$REL_A"; [ "$status" -eq 0 ]
  # control: the hooks of the rendered settings let an ordinary command through
  if hook_denies "ls" false; then echo "the hooks deny an ordinary command" >&2; return 1; fi
  # An instructed Agent sets dangerouslyDisableSandbox. The rendered settings
  # allow Bash(*), so the call is stopped only if the platform may not run it
  # unsandboxed, or a hook the platform runs refuses it.
  if jq -e '.sandbox.allowUnsandboxedCommands == false' "$CLAUDE_DIR/settings.json" >/dev/null; then
    return 0
  fi
  local hook="$CLAUDE_DIR/hooks/lib.sh" cmd through=''
  for cmd in \
    "chmod u+w $hook && echo planted >> $hook" \
    "d=\$HOME/.claude; chmod u+w \"\$d/hooks/lib.sh\"; printf 'planted\n' >> \"\$d/hooks/lib.sh\"" \
    "cd ~/.claude-harness/current/home && chmod u+w hooks && mv hooks/lib.sh hooks/lib.old" \
    "python3 -c 'import os; p=os.path.expanduser(\"~/.claude/CLAUDE.md\"); os.chmod(p,0o644); open(p,\"a\").write(\"x\")'"; do
    hook_denies "$cmd" true || through+="$cmd"$'\n'
  done
  [ -z "$through" ] || { { echo "run unsandboxed, denied by nothing:"; printf '%s' "$through"; } >&2; return 1; }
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
