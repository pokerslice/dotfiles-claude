#!/usr/bin/env bats
# @verifies REQ-478
#
# REQ-478 — edits to protected paths require an active work-item context
#
# The protected-path gate (home/hooks/gate-tracked-edit.sh), including the
# spellings a case-insensitive filesystem resolves to a protected path
# (AB#741), plus the hook-wide checks (no bash 4+ construct; the shipped
# settings' deny entries for the governance layer's own state).
#
# Fixture-level coverage of the Phase 3 governance hooks. Each case is a piece
# of hook-contract JSON on stdin and an exit code out: 0 allows the tool call,
# 2 denies it with the reason on stderr.
#
# One of the files tests/harness/gate-hooks.bats was split into by requirement
# (AB#793), so the bar's --jobs pool can run them in parallel. The shared
# setup/teardown, fixtures and hook drivers live in gate-hooks-helpers.bash.
#
# The requirement-tagged suites under tests/requirements/ are authored
# separately; these are the mechanism's own fixtures.

load gate-hooks-helpers

# --- REQ-478: the protected-path gate ---------------------------------------

@test "REQ-478: a project that declares no protected paths is not gated" {
  R="$WORK/plain"
  mkproject "$R"
  rm "$R/.claude/gate.json"

  run gate Edit "$R/home/hooks/anything.sh"
  [ "$status" -eq 0 ]
  [ "$(log_lines)" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a protected edit without work-item context is denied and says how to get one" {
  R="$WORK/gated"
  mkproject "$R"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
  grep -qF ".claude/wi-context.json" <<<"$output"
  grep -qF "CLAUDE_GATE_OVERRIDE=1" <<<"$output"
}

@test "REQ-478: a protected edit with an active work-item context is allowed" {
  R="$WORK/gated"
  mkproject "$R"
  mkmarker "$R"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  run gate Write "$R/scripts/new-thing.sh"
  [ "$status" -eq 0 ]

  run gate MultiEdit "$R/.github/workflows/ci.yml"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a marker without a work-item id does not authorize the edit" {
  R="$WORK/gated"
  mkproject "$R"
  printf '{"note":"I am working on something"}\n' >"$R/.claude/wi-context.json"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]

  # An empty or whitespace-only marker holds no id either. (Plain `jq -e` over
  # it produces no value, and jq 1.6 then exits 0 — which granted access.)
  : >"$R/.claude/wi-context.json"
  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  printf ' \n\n' >"$R/.claude/wi-context.json"
  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]
}

@test "REQ-478: paths outside the protected set are never gated" {
  R="$WORK/gated"
  mkproject "$R"

  run gate Edit "$R/docs/readme.md"
  [ "$status" -eq 0 ]
  run gate Write "$R/README.md"
  [ "$status" -eq 0 ]
  [ "$(log_lines)" -eq 0 ]
}

@test "REQ-478: '**' protects nested paths but a single '*' does not cross a directory boundary" {
  R="$WORK/globs"
  mkproject "$R"
  printf '{"protected":["scripts/*.sh"]}\n' >"$R/.claude/gate.json"

  run gate Edit "$R/scripts/top.sh"
  [ "$status" -eq 2 ]

  mkdir -p "$R/scripts/boards"
  run gate Edit "$R/scripts/boards/nested.sh"
  [ "$status" -eq 0 ]
}

@test "REQ-478: an inherited worktree without its own marker is a fresh checkpoint, not an inherited permission" {
  R="$WORK/main-tree"
  mkproject "$R"
  mkmarker "$R"               # the ORIGINAL session's context, in the main tree

  WT="$WORK/inherited"
  git -C "$R" worktree add -q -b feat/inherited "$WT"
  [ -f "$WT/.claude/gate.json" ]       # gate.json is tracked, so it travels
  [ ! -f "$WT/.claude/wi-context.json" ]  # the marker does not

  run gate Edit "$WT/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  grep -qF "BLOCKED" <<<"$output"
}

@test "REQ-478: a work-item context in one project does not authorize an edit in another" {
  A="$WORK/project-a"
  B="$WORK/project-b"
  mkproject "$A"
  mkproject "$B"
  mkmarker "$A"

  run gate Edit "$A/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  run gate Edit "$B/home/hooks/x.sh"
  [ "$status" -eq 2 ]
}

@test "REQ-478: the gate fails OPEN on a gate.json it cannot parse, and records the fault" {
  R="$WORK/broken"
  mkproject "$R"
  printf '{"protected": [ , ]\n' >"$R/.claude/gate.json"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 0 ]

  run jq -e 'select(.event == "fault") | .reason' "$LOG"
  [ "$status" -eq 0 ]
}

@test "REQ-478: a gate.json without a 'protected' array fails open and records the fault" {
  R="$WORK/shapeless"
  mkproject "$R"
  printf '{"paths":["home/**"]}\n' >"$R/.claude/gate.json"

  run gate Edit "$R/home/hooks/x.sh"
  [ "$status" -eq 0 ]
  run grep -c '"event":"fault"' "$LOG"
  [ "$status" -eq 0 ]
}

@test "REQ-478: an explicit override allows the edit" {
  R="$WORK/gated"
  mkproject "$R"

  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Edit\",\"tool_input\":{\"file_path\":\"$R/home/hooks/x.sh\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 0 ]
}

@test "REQ-478: a fully protected project acquires context through the drain's marker, never an edit-tool write of it (AB#986)" {
  R="$WORK/allprotected"
  mkproject "$R"
  printf '{"protected":["**"]}\n' >"$R/.claude/gate.json"

  # No context: every edit is protected, so it is denied and says how to get one.
  run gate Write "$R/docs/readme.md"
  [ "$status" -eq 2 ]
  grep -qF ".claude/wi-context.json" <<<"$output"

  # The edit tools cannot grant the context themselves — not even with the
  # override — and the denial points at the drain, which writes the marker.
  run gate Write "$R/.claude/wi-context.json"
  [ "$status" -eq 2 ]
  grep -qF "never write" <<<"$output"
  grep -qF "drain" <<<"$output"
  run env CLAUDE_GATE_OVERRIDE=1 bash -c \
    "printf '{\"tool_name\":\"Write\",\"tool_input\":{\"file_path\":\"$R/.claude/wi-context.json\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 2 ]
  [ ! -e "$R/.claude/wi-context.json" ]

  # The marker the drain writes (through the shell) is the context, and with it
  # the fully protected project is editable.
  mkmarker "$R"
  run gate Write "$R/docs/readme.md"
  [ "$status" -eq 0 ]
}

# ---------------------------------------------------------------------------
# Review round 2 — regressions for defects found by independent review. Each
# case below was a VERIFIED bypass or false positive against the first
# revision of these hooks, not a hypothetical.
# ---------------------------------------------------------------------------

@test "REQ-478: a symlink whose LEAF points at a protected file is judged as that file" {
  R="$WORK/gated"
  mkproject "$R"
  printf 'x\n' >"$R/home/hooks/real.sh"
  ln -s "$R/home/hooks/real.sh" "$R/docs/innocent.md"

  run gate Edit "$R/docs/innocent.md"
  [ "$status" -eq 2 ]
  grep -qF "home/hooks/real.sh" <<<"$output"
}

@test "REQ-478: a symlink from OUTSIDE the project into a protected path is judged as that path" {
  # The shape that matters: ~/.claude/CLAUDE.md is a symlink into the repo's
  # home/CLAUDE.md, so editing the runtime alias edits the protected source.
  R="$WORK/gated"
  mkproject "$R"
  printf 'y\n' >"$R/home/CLAUDE.md"
  mkdir -p "$FAKE_HOME/.claude"
  ln -s "$R/home/CLAUDE.md" "$FAKE_HOME/.claude/CLAUDE.md"

  run gate Edit "$FAKE_HOME/.claude/CLAUDE.md"
  [ "$status" -eq 2 ]
  grep -qF "home/CLAUDE.md" <<<"$output"
}

@test "REQ-478: '..' through a non-existent directory is collapsed before matching" {
  R="$WORK/gated"
  mkproject "$R"

  run gate Write "$R/zz/../home/hooks/x.sh"
  [ "$status" -eq 2 ]

  run gate Write "$R/zz/../docs/notes.md"
  [ "$status" -eq 0 ]

  run gate Write "$R/./home/./hooks/../hooks/x.sh"
  [ "$status" -eq 2 ]
}

@test "REQ-478: a path that cannot be resolved at all fails CLOSED" {
  R="$WORK/gated"
  mkproject "$R"
  ln -s "$R/docs/loop-b" "$R/docs/loop-a"
  ln -s "$R/docs/loop-a" "$R/docs/loop-b"

  run gate Edit "$R/docs/loop-a"
  [ "$status" -eq 2 ]
  grep -qF "could not be safely resolved" <<<"$output"
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a differently-cased spelling of a protected path is gated like the canonical one (AB#741)" {
  R="$WORK/gated"
  mkproject_741 "$R"
  local p
  # existing leaves, a not-yet-existing leaf, and all-uppercase / mixed-case
  # directories under the project
  for p in Board.env BOARD.ENV .claude/GATE.json .claude/Gate.Json \
           .claude/Requirements.json Forge.env HOME/HOOKS/X.SH Scripts/new.sh; do
    run gate_json Write "$R/$p"
    echo "no marker: $p -> $status"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *BLOCKED* ]] || return 1
    [[ "$output" == *".claude/wi-context.json"* ]] || return 1
  done
  run jq -se 'any(.[]; .event == "deny" and (.path | ascii_downcase) == "board.env")' "$LOG"
  [ "$status" -eq 0 ]
  # What is judged and reported is the STORED spelling: on a case-insensitive
  # filesystem BOARD.ENV is the existing board.env; elsewhere it is its own name.
  run gate_json Write "$R/BOARD.ENV"
  if fs_case_insensitive; then
    [[ "$output" == *"'board.env' is a protected path"* ]]
  else
    [[ "$output" == *"'BOARD.ENV' is a protected path"* ]]
  fi

  mkmarker "$R"
  for p in Board.env BOARD.ENV .claude/GATE.json HOME/HOOKS/X.SH Scripts/new.sh; do
    run gate_json Write "$R/$p"
    echo "marker: $p -> $status"
    [ "$status" -eq 0 ] || return 1
  done

  # controls: an unprotected upper-case name, and a genuinely outside path
  rm "$R/.claude/wi-context.json"
  run gate_json Write "$R/docs/README.md"
  [ "$status" -eq 0 ]
  mkdir -p "$WORK/elsewhere"
  run gate_json Write "$WORK/elsewhere/Board.env"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a differently-cased directory on the way to a protected path is not outside the project (AB#741)" {
  # The alias has to EXIST to reach a worktree through it; on a case-sensitive
  # filesystem .claude/WORKTREES is simply a different (absent) directory and
  # there is nothing to bypass, so this is the one FS-dependent assertion.
  fs_case_insensitive || skip "needs a case-insensitive filesystem: the directory alias cannot exist here"
  R="$WORK/main-tree"
  mkproject "$R"
  WT="$R/.claude/worktrees/wt"
  git -C "$R" worktree add -q -b feat/wt "$WT"
  mkdir -p "$WT/home/hooks"   # untracked, so the worktree does not carry it
  printf 'x\n' >"$WT/home/hooks/x.sh"
  local p up
  up="$(printf '%s' "$WT/home/hooks/x.sh" | tr '[:lower:]' '[:upper:]')"
  for p in "$R/.claude/WORKTREES/wt/home/hooks/x.sh" "$R/.claude/Worktrees/WT/Home/hooks/x.sh" "$up"; do
    run gate_json Edit "$p"
    echo "no marker: $p -> $status $output"
    [ "$status" -eq 2 ] || return 1
    # judged inside the WORKTREE, under the spelling the filesystem STORES —
    # compared exactly, so a gate that judged the caller's spelling fails here
    [[ "$output" == *"'home/hooks/x.sh' is a protected path in $WT,"* ]] || return 1
  done
  # a not-yet-existing leaf keeps the caller's spelling; its directories do not
  run gate_json Write "$R/.claude/WORKTREES/WT/HOME/hooks/New.sh"
  [ "$status" -eq 2 ]
  [[ "$output" == *"'home/hooks/New.sh' is a protected path in $WT,"* ]]

  mkmarker "$WT"
  for p in "$R/.claude/WORKTREES/wt/home/hooks/x.sh" "$up"; do
    run gate_json Edit "$p"
    [ "$status" -eq 0 ] || return 1
  done
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a Unicode-folded spelling of a protected path is gated, and non-ASCII names need a context (AB#741)" {
  R="$WORK/gated"
  mkproject_741 "$R"
  local p
  for p in ".claude/gate.j${LONG_S}on" ".claude/requirements.j${LONG_S}on" \
           "${LONG_S}cripts/x.sh" "docs/caf"$'\xc3\xa9'".md"; do
    run gate_json Write "$R/$p"
    echo "no marker: $p -> $status"
    [ "$status" -eq 2 ] || return 1
    [[ "$output" == *BLOCKED* ]] || return 1
  done
  # A not-yet-existing non-ASCII name has no stored spelling to recover: it is
  # treated as protected, and both the denial and the record say so.
  run gate_json Write "$R/docs/caf"$'\xc3\xa9'".md"
  [[ "$output" == *"not-yet-existing name in it contains non-ASCII"* ]]
  run jq -se 'any(.[]; .event == "deny" and (.reason | test("treated as protected: a not-yet-existing name")))' "$LOG"
  [ "$status" -eq 0 ]

  # An EXISTING non-ASCII name in an unprotected area is judged by its stored
  # spelling and is not gated (REQ-478: unprotected paths are never gated).
  mkdir -p "$R/docs/Pr"$'\xc3\xa4'"sentation"
  printf 'x\n' >"$R/docs/"$'\xc3\x96'"versikt.md"
  printf 'x\n' >"$R/docs/Pr"$'\xc3\xa4'"sentation/notes.md"
  for p in "docs/"$'\xc3\x96'"versikt.md" "docs/Pr"$'\xc3\xa4'"sentation/notes.md"; do
    run gate_json Write "$R/$p"
    echo "existing: $p -> $status"
    [ "$status" -eq 0 ] || return 1
  done
  # ...but a new file under an existing non-ASCII directory is a new name
  run gate_json Write "$R/docs/Pr"$'\xc3\xa4'"sentation/n"$'\xc3\xa9'"u.md"
  [ "$status" -eq 2 ]

  mkmarker "$R"
  for p in ".claude/gate.j${LONG_S}on" "docs/caf"$'\xc3\xa9'".md"; do
    run gate_json Write "$R/$p"
    [ "$status" -eq 0 ] || return 1
  done
  # the explicit override admits it too, and its record says why it was gated
  rm "$R/.claude/wi-context.json"
  CLAUDE_GATE_OVERRIDE=1 run gate_json Write "$R/docs/caf"$'\xc3\xa9'".md"
  [ "$status" -eq 0 ]
  run jq -se 'any(.[]; .event == "override" and (.reason | test("treated as protected")))' "$LOG"
  [ "$status" -eq 0 ]
  # an ASCII unprotected path is untouched by the non-ASCII rule
  run gate_json Write "$R/docs/notes.md"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: an aliased spelling is judged the same through every input key, and the explicit override still applies (AB#741)" {
  R="$WORK/gated"
  mkproject_741 "$R"
  local key spelled
  # file_path is covered above; the hook also honours notebook_path and path
  for key in notebook_path path; do
    for spelled in "$R/Board.env" "$R/.claude/GATE.json" "$R/HOME/hooks/x.sh" \
                   "$R/.claude/gate.j${LONG_S}on"; do
      run bash -c 'jq -cn --arg k "$1" --arg p "$2" "{tool_name:\"NotebookEdit\", tool_input:{(\$k):\$p}}" | "$3"' _ "$key" "$spelled" "$HOOKS/gate-tracked-edit.sh"
      echo "no marker: $key $spelled -> $status"
      [ "$status" -eq 2 ] || return 1
      [[ "$output" == *BLOCKED* ]] || return 1
    done
  done
  mkmarker "$R"
  for key in notebook_path path; do
    for spelled in "$R/Board.env" "$R/HOME/hooks/x.sh" "$R/.claude/gate.j${LONG_S}on"; do
      run bash -c 'jq -cn --arg k "$1" --arg p "$2" "{tool_name:\"NotebookEdit\", tool_input:{(\$k):\$p}}" | "$3"' _ "$key" "$spelled" "$HOOKS/gate-tracked-edit.sh"
      [ "$status" -eq 0 ] || return 1
    done
  done

  # the explicit, recorded override admits an aliased spelling without a context
  rm "$R/.claude/wi-context.json"
  CLAUDE_GATE_OVERRIDE=1 run gate_json Write "$R/BOARD.ENV"
  [ "$status" -eq 0 ]
  run jq -se 'any(.[]; .event == "override" and (.path | ascii_downcase) == "board.env")' "$LOG"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: an upper-case protected glob protects its canonical and its aliased spellings (AB#741)" {
  # Globs are matched ASCII case-insensitively like the path: a gate.json that
  # spells .claude/CLAUDE.md (a real glob in use) protects that very file, and
  # Docs/** protects docs/.
  R="$WORK/uppercase-glob"
  mkproject "$R"
  printf '{"protected":[".claude/CLAUDE.md","Docs/**"]}\n' >"$R/.claude/gate.json"
  printf 'x\n' >"$R/.claude/CLAUDE.md"
  local p
  for p in .claude/CLAUDE.md .claude/claude.md .claude/Claude.MD docs/readme.md DOCS/new.md; do
    run gate_json Write "$R/$p"
    echo "no marker: $p -> $status"
    [ "$status" -eq 2 ] || return 1
  done
  run gate_json Write "$R/.claude/other.md"
  [ "$status" -eq 0 ]
}

# Not a falsification anchor: this pins the ABSENCE of over-denial, which the
# base never had. It goes red against the AB#741 round-1 hook, which denied
# every path whose spelling did not strip against git's toplevel.
@test "REQ-478: a path git reports another toplevel for is judged where it really is, not denied (AB#741)" {
  R="$WORK/gated"
  mkproject "$R"
  mkdir -p "$WORK/elsewhere"
  # A GIT_DIR / GIT_WORK_TREE leaking into the hook's environment makes git name
  # $R as the toplevel of every path, including ones nowhere near it.
  GIT_DIR="$R/.git" GIT_WORK_TREE="$R" run gate_json Write "$WORK/elsewhere/notes.md"
  [ "$status" -eq 0 ]
  GIT_DIR="$R/.git" GIT_WORK_TREE="$R" run gate_json Write "$R/docs/readme.md"
  [ "$status" -eq 0 ]
  GIT_DIR="$R/.git" GIT_WORK_TREE="$R" run gate_json Write "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a firmlink spelling of a project path is judged by inode, inside the project (AB#741)" {
  # macOS reaches every data-volume path through /System/Volumes/Data as well;
  # realpath keeps that spelling while git reports the short one, so no string
  # prefix matches — containment has to be decided by inode.
  R="$WORK/gated"
  mkproject "$R"
  F="/System/Volumes/Data$R"
  { [ -d "$F" ] && [ "$F" -ef "$R" ]; } || skip "needs the macOS data-volume firmlink: $F is not the project here"
  run gate_json Write "$F/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  [[ "$output" == *"'home/hooks/x.sh' is a protected path in $R,"* ]]
  run gate_json Write "$F/docs/readme.md"
  [ "$status" -eq 0 ]
  mkmarker "$R"
  run gate_json Write "$F/home/hooks/x.sh"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: an existing name stored with a non-ASCII spelling of a protected name is gated (AB#741)" {
  # A directory CREATED as <U+017F>ecrets (long s) is stored that way, and on a
  # folding filesystem secrets/ resolves to it; a file created as <U+212A>eys.env
  # (Kelvin sign) answers to keys.env. Their stored spellings match no glob.
  R="$WORK/gated"
  mkproject "$R"
  printf '{"protected":["secrets/**","keys.env"]}\n' >"$R/.claude/gate.json"
  local K=$'\xe2\x84\xaa'
  mkdir "$R/${LONG_S}ecrets"
  printf 'k\n' >"$R/${LONG_S}ecrets/k.txt"
  printf 'k\n' >"$R/${K}eys.env"
  local p
  for p in "${LONG_S}ecrets/k.txt" "${K}eys.env"; do
    run gate_json Write "$R/$p"
    echo "$p -> $status $output"
    if fs_case_insensitive; then
      [ "$status" -eq 2 ] || return 1
      [[ "$output" == *"a spelling the filesystem resolves to, or may fold onto, a protected path"* ]] || return 1
    else
      # no folding: an unrelated existing name, judged by its own spelling
      [ "$status" -eq 0 ] || return 1
    fi
  done
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: without realpath an existing non-ASCII name is not judged, and ~/.claude is still compared by inode (AB#741)" {
  # A copy of the hooks whose realpath(1) and external pwd are unreachable: the
  # environment hook_canonical_path degrades to, where the caller's spelling of
  # an existing name is all there is. (A tree without those lookups copies
  # unchanged — it is that environment already.)
  local D="$WORK/hooks-degraded"
  mkdir -p "$D"
  cp "$HOOKS"/*.sh "$D/"
  sed -e 's#^HOOK_REALPATH_BINS=.*#HOOK_REALPATH_BINS=(/nonexistent/realpath)#' \
      -e 's#/bin/pwd#/nonexistent/pwd#g' "$HOOKS/lib.sh" >"$D/lib.sh"
  run grep -nE '^[^#]*(/usr)?/bin/(realpath|pwd)' "$D/lib.sh"
  [ "$status" -ne 0 ]
  dgate() {
    jq -cn --arg p "$1" '{tool_name:"Write",tool_input:{file_path:$p}}' | "$D/gate-tracked-edit.sh"
  }
  R="$WORK/gated"
  mkproject_741 "$R"
  printf 'x\n' >"$R/docs/"$'\xc3\x96'"versikt.md"
  run dgate "$R/docs/"$'\xc3\x96'"versikt.md"
  echo "$output"
  [ "$status" -eq 2 ]
  [[ "$output" == *"no realpath(1)"* ]]
  run dgate "$R/docs/readme.md"
  [ "$status" -eq 0 ]
  run dgate "$R/BOARD.ENV"
  [ "$status" -eq 2 ]
  mkmarker "$R"
  run dgate "$R/docs/"$'\xc3\x96'"versikt.md"
  [ "$status" -eq 0 ]
  # likewise an EXISTING non-ASCII name directly in ~/.claude: its stored
  # spelling cannot be read, so it might be the authorization
  mkdir -p "$HOME/.claude"
  printf 'x\n' >"$HOME/.claude/n"$'\xc3\xb6'"tes.md"
  run dgate "$HOME/.claude/n"$'\xc3\xb6'"tes.md"
  [ "$status" -eq 2 ]

  # The override directory is compared by inode, not by a spelling nothing could
  # re-read: a Unicode-folded HOME component still reaches ~/.claude.
  if fs_case_insensitive; then
    mkdir -p "$WORK/homes/.claude"
    HOME="$WORK/homes" run dgate "$WORK/home${LONG_S}/.claude/gate-override.json"
    echo "$output"
    [ "$status" -eq 2 ]
    [[ "$output" == *"override authorization"* ]]
  fi
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a protected name reached through an existing directory stored under a folded spelling is gated, at any depth (AB#741)" {
  # The directory exists under a spelling that differs from the glob's in a
  # non-ASCII way (long s, NFD vs NFC, a non-ASCII capital), and the protected
  # file below it does not exist yet — or sits deeper than the directory.
  R="$WORK/gated"
  mkproject "$R"
  local NFC="Caf"$'\xc3\xa9' NFD="Cafe"$'\xcc\x81' OU=$'\xc3\x96' ou=$'\xc3\xb6' p
  printf '{"protected":["secrets/key.txt","secrets/keys/**","%s/settings.json","%sversikt/budget.md"]}\n' \
    "$NFC" "$ou" >"$R/.claude/gate.json"
  mkdir "$R/${LONG_S}ecrets" "$R/$NFD" "$R/${OU}versikt"
  # the glob's own spellings, in any ASCII case: protected on every filesystem
  for p in secrets/key.txt SECRETS/KEY.TXT secrets/keys/id_rsa SECRETS/Keys/id_rsa \
           "$NFC/settings.json" "${ou}versikt/budget.md"; do
    run gate_json Write "$R/$p"
    echo "glob spelling: $p -> $status"
    [ "$status" -eq 2 ] || return 1
  done
  # the STORED spellings: the protected files where the filesystem folds them
  # together, unrelated names where it keeps them apart
  for p in "${LONG_S}ecrets/key.txt" "${LONG_S}ecrets/keys/id_rsa" "$NFD/settings.json" \
           "${OU}versikt/budget.md"; do
    run gate_json Write "$R/$p"
    echo "stored spelling: $p -> $status"
    if fs_case_insensitive; then
      [ "$status" -eq 2 ] || return 1
    else
      [ "$status" -eq 0 ] || return 1
    fi
  done
  # controls: other names under those same directories are not protected
  for p in "${LONG_S}ecrets/other.txt" "$NFD/other.json" "${OU}versikt/notes.md"; do
    run gate_json Write "$R/$p"
    echo "control: $p -> $status"
    [ "$status" -eq 0 ] || return 1
  done
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a non-ASCII glob protects the ASCII spellings a folding filesystem resolves to it (AB#741)" {
  R="$WORK/gated"
  mkproject "$R"
  local SZ=$'\xc3\x9f'
  printf '{"protected":["stra%se/**"]}\n' "$SZ" >"$R/.claude/gate.json"
  # not yet existing: strasse may fold onto straße, so it is protected
  run gate_json Write "$R/strasse/new.md"
  [ "$status" -eq 2 ]
  run gate_json Write "$R/strassen/new.md"
  [ "$status" -eq 0 ]
  # existing: the filesystem says whether strasse IS straße
  mkdir "$R/strasse"
  printf 'x\n' >"$R/strasse/old.md"
  run gate_json Write "$R/strasse/old.md"
  if [ "$R/stra${SZ}e" -ef "$R/strasse" ]; then
    [ "$status" -eq 2 ]
  else
    [ "$status" -eq 0 ]
  fi
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a wildcard glob still protects a name stored under a folded spelling (AB#741)" {
  # **/secret.key cannot be anchored at a directory, and keys*.env cannot be
  # looked up at all; a name stored with a Kelvin sign (U+212A, which folds to k)
  # is still the protected name.
  R="$WORK/gated"
  mkproject "$R"
  local K=$'\xe2\x84\xaa'
  printf 'k\n' >"$R/docs/secret.${K}ey"
  printf 'k\n' >"$R/${K}eys.env"
  # Each glob on its own, so neither masks the other.
  printf '{"protected":["keys*.env"]}\n' >"$R/.claude/gate.json"
  # a non-ASCII name against a pattern component: not judged, so protected
  run gate_json Write "$R/${K}eys.env"
  [ "$status" -eq 2 ]
  run gate_json Write "$R/notkeys.env"
  [ "$status" -eq 0 ]

  printf '{"protected":["**/secret.key"]}\n' >"$R/.claude/gate.json"
  # a literal component: the filesystem decides
  run gate_json Write "$R/docs/secret.${K}ey"
  if fs_case_insensitive; then
    [ "$status" -eq 2 ]
  else
    [ "$status" -eq 0 ]
  fi
  run gate_json Write "$R/docs/secret.key"
  [ "$status" -eq 2 ]
  run gate_json Write "$R/docs/secret.txt"
  [ "$status" -eq 0 ]
  run gate_json Write "$R/notkeys.env"
  [ "$status" -eq 0 ]
}

# Not a falsification anchor: this pins the ABSENCE of over-denial — a stored
# non-ASCII name that a wildcard glob cannot match is not protected by it. The
# base never protected these; the round-2 hook did (any non-ASCII name in a
# project with a wildcard-led glob).
@test "REQ-478: a non-ASCII name is not protected by a wildcard glob it cannot match (AB#741)" {
  R="$WORK/gated"
  mkproject "$R"
  local K=$'\xe2\x84\xaa'
  printf 'k\n' >"$R/docs/secret.${K}ey"
  printf 'k\n' >"$R/${K}eys.env"
  printf '{"protected":["keys*.env"]}\n' >"$R/.claude/gate.json"
  run gate_json Write "$R/docs/secret.${K}ey"
  [ "$status" -eq 0 ]
  printf '{"protected":["**/secret.key"]}\n' >"$R/.claude/gate.json"
  run gate_json Write "$R/${K}eys.env"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a realpath that names another file, or echoes the caller's spelling, cannot steer the judgment (AB#741)" {
  # Copies of the hooks wired to a fake realpath(1). One answers with an
  # unrelated file: the "must name the same file" guard rejects it, and the
  # protected paths stay protected. The other echoes the caller's spelling — what
  # GNU realpath does in a Linux casefold directory — so the fold-aware match
  # has to see through a typed <U+017F>ecrets on its own.
  local F="$WORK/fake-bin" v
  mkdir -p "$F" "$WORK/elsewhere"
  printf 'x\n' >"$WORK/elsewhere/decoy"
  printf '#!/bin/sh\nprintf "%%s" "%s"\n' "$WORK/elsewhere/decoy" >"$F/realpath-other"
  printf '#!/bin/sh\n[ "$1" = "--" ] && shift\nprintf "%%s" "$1"\n' >"$F/realpath-echo"
  chmod +x "$F/realpath-other" "$F/realpath-echo"
  for v in other echo; do
    mkdir -p "$WORK/hooks-$v"
    cp "$HOOKS"/*.sh "$WORK/hooks-$v/"
    sed "s#^HOOK_REALPATH_BINS=.*#HOOK_REALPATH_BINS=($F/realpath-$v)#" "$HOOKS/lib.sh" >"$WORK/hooks-$v/lib.sh"
  done
  vgate() {  # vgate <variant> <path>
    jq -cn --arg p "$2" '{tool_name:"Write",tool_input:{file_path:$p}}' | "$WORK/hooks-$1/gate-tracked-edit.sh"
  }
  R="$WORK/gated"
  mkproject_741 "$R"
  run vgate other "$R/home/hooks/x.sh"
  [ "$status" -eq 2 ]
  run vgate other "$R/board.env"
  [ "$status" -eq 2 ]
  run vgate echo "$R/BOARD.ENV"
  [ "$status" -eq 2 ]

  if fs_case_insensitive; then
    R2="$WORK/casefold-sim"
    mkproject "$R2"
    printf '{"protected":["secrets/key.txt"]}\n' >"$R2/.claude/gate.json"
    mkdir "$R2/secrets"
    run vgate echo "$R2/${LONG_S}ecrets/key.txt"
    echo "$output"
    [ "$status" -eq 2 ]
    run vgate echo "$R2/${LONG_S}ecrets/other.txt"
    [ "$status" -eq 0 ]
  fi
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a marker that is a link to another file exempts nothing, and a planted link cannot steer the case probe (AB#741)" {
  R="$WORK/gated"
  mkproject "$R"
  printf 'protected content\n' >"$R/home/hooks/x.sh"
  local p
  # a SYMLINKED marker does not make its target a marker write
  ln -s ../home/hooks/x.sh "$R/.claude/wi-context.json"
  for p in home/hooks/x.sh HOME/hooks/X.SH; do
    run gate_json Write "$R/$p"
    echo "symlinked marker: $p -> $status"
    [ "$status" -eq 2 ] || return 1
  done
  # a HARD-LINKED marker neither, and writing through its own name writes the
  # protected file, so that is gated too
  rm "$R/.claude/wi-context.json"
  ln "$R/home/hooks/x.sh" "$R/.claude/wi-context.json"
  for p in home/hooks/x.sh HOME/hooks/X.SH .claude/wi-context.json; do
    run gate_json Write "$R/$p"
    echo "hard-linked marker: $p -> $status"
    [ "$status" -eq 2 ] || return 1
  done
  # and no record claims a marker was written
  run jq -se 'any(.[]; .event == "context")' "$LOG"
  [ "$status" -eq 1 ]

  # A marker symlinked to another file INSIDE .claude, under a non-ASCII name
  # the name rule alone would let through, is still not the marker.
  rm "$R/.claude/wi-context.json"
  printf '{"protected":["**"]}\n' >"$R/.claude/gate.json"
  printf 'x\n' >"$R/.claude/n"$'\xc3\xa9'"w.json"
  ln -s "n"$'\xc3\xa9'"w.json" "$R/.claude/wi-context.json"
  run gate_json Write "$R/.claude/n"$'\xc3\xa9'"w.json"
  [ "$status" -eq 2 ]
  # A file merely NAMED wi-context.json elsewhere is not the marker either.
  rm "$R/.claude/wi-context.json"
  run gate_json Write "$R/home/hooks/wi-context.json"
  [ "$status" -eq 2 ]

  # The case probe: a gate.json with a second hard link — or, where the
  # filesystem keeps case apart, a planted GATE.JSON link — reads as
  # case-SENSITIVE, so another spelling of the marker is judged as an edit.
  rm -f "$R/.claude/wi-context.json"
  printf '{"protected":["**"]}\n' >"$R/.claude/gate.json"
  if fs_case_insensitive; then
    ln "$R/.claude/gate.json" "$R/.claude/gate-link.json"
  else
    ln "$R/.claude/gate.json" "$R/.claude/GATE.JSON"
  fi
  run gate_json Write "$R/.claude/WI-CONTEXT.json"
  [ "$status" -eq 2 ]
  if ! fs_case_insensitive; then
    rm "$R/.claude/GATE.JSON"
    ln -s gate.json "$R/.claude/GATE.JSON"
    run gate_json Write "$R/.claude/WI-CONTEXT.json"
    [ "$status" -eq 2 ]
  fi
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a hard link to a protected file is gated like the file (AB#741)" {
  R="$WORK/gated"
  mkproject "$R"
  printf 'x\n' >"$R/home/hooks/real.sh"
  ln "$R/home/hooks/real.sh" "$R/docs/innocent.md"
  run gate_json Write "$R/docs/innocent.md"
  [ "$status" -eq 2 ]
  [[ "$output" == *"more than one hard link"* ]]
  run gate_json Write "$R/docs/readme.md"
  [ "$status" -eq 0 ]
  mkmarker "$R"
  run gate_json Write "$R/docs/innocent.md"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a glob with '**' inside a component crosses '/' under folding too (AB#741)" {
  # hook_glob_to_regex reads **.key, sec** and conf/**secret* as crossing '/';
  # the fold-aware match has to as well, for names stored under folded
  # spellings (Kelvin sign, long s) — and without protecting unrelated names.
  R="$WORK/gated"
  mkproject "$R"
  local K=$'\xe2\x84\xaa' E=$'\xc3\xa9' p
  mkdir -p "$R/sub/deep" "$R/${LONG_S}ecrets" "$R/conf/x" "$R/docs/x" "$R/docs/$E" "$R/sxd"
  for p in "sub/deep/id.${K}ey" "conf/x/my${LONG_S}ecret.txt" "docs/x/my${LONG_S}ecret.txt" "docs/$E/x.txt" \
           "sxd/$E.txt"; do
    printf 'x\n' >"$R/$p"
  done
  check() {  # check <glob> <want> <path>...
    local glob="$1" want="$2" q
    shift 2
    printf '{"protected":["%s"]}\n' "$glob" >"$R/.claude/gate.json"
    for q in "$@"; do
      run gate_json Write "$R/$q"
      echo "$glob: $q -> $status (want $want)"
      [ "$status" -eq "$want" ] || return 1
    done
  }
  # the folded spellings, and their plain-ASCII equivalents: protected
  check '**.key' 2 "sub/deep/id.${K}ey" sub/deep/id.key
  check 'sec**' 2 "${LONG_S}ecrets/a/new.txt" secrets/a/new.txt
  check 'conf/**secret*' 2 "conf/x/my${LONG_S}ecret.txt" conf/x/mysecret.txt
  # unrelated names, ASCII or not: admitted
  check '**.key' 0 "docs/$E/x.txt" "docs/x/my${LONG_S}ecret.txt" docs/readme.md
  check 'sec**' 0 "docs/$E/x.txt" "docs/x/my${LONG_S}ecret.txt"
  check 'conf/**secret*' 0 conf/x/other.txt "docs/x/my${LONG_S}ecret.txt" "docs/$E/x.txt"
  # what precedes the '**' must match the start of its own component, wildcard
  # and all (sxd is not s?c...), even when a non-ASCII name follows deeper
  check 's?c**' 2 "${LONG_S}ecrets/a/new.txt" secrets/a/new.txt
  check 's?c**' 0 "sxd/$E.txt"
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a fold-aware match that would backtrack too long is cut off and fails closed (AB#741)" {
  # Several '**' against a deep path cost ~ depth^(number of '**'); a hook the
  # harness kills on its timeout lets the edit through. The match has a step
  # budget, past which the path is treated as protected, promptly and saying so.
  # "Promptly" is the gate's CPU time, not the wall clock (AB#881): a loaded
  # host slows the clock, not the work. The input is encoded before the
  # measurement, so jq's share is not counted. A gate that WAITS is caught only
  # by the hang guard, which kills it at GATE_HOOKS_HANG_S
  # (gate-hooks-helpers.bash): $killed is asserted 0.
  R="$WORK/gated"
  mkproject "$R"
  printf '{"protected":["**/*/**/*/**/x.k%sy"]}\n' $'\xc3\xa9' >"$R/.claude/gate.json"
  local p="$R" i
  for (( i = 0; i < 45; i++ )); do p="$p/a"; done
  gate_input Write "$p/y.txt" >"$WORK/in.json"
  _cpu_run "$WORK/in.json" "$HOOKS/gate-tracked-edit.sh"
  echo "status=$status cpu=${cpu}ms wall=${wall}s killed=$killed output=$output"
  [ "$killed" -eq 0 ]
  [ "$status" -eq 2 ]
  [[ "$output" == *"matcher budget exceeded"* ]]
  [ "$cpu" -lt 30000 ]
  run jq -se 'any(.[]; .event == "deny" and (.reason | test("treated as protected: matcher budget exceeded")))' "$LOG"
  [ "$status" -eq 0 ]
  # a shallow path is judged in full, and this one is not protected
  run gate_json Write "$R/a/a/y.txt"
  [ "$status" -eq 0 ]
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: a huge document or an over-long path is judged promptly, with jq and without (AB#986)" {
  # A hook the harness kills on its timeout lets the edit through, so no input
  # may make the gate run that long: the jq-free parser was quadratic in how far
  # into the document a path field sits, and path resolution in the path's
  # length. "Promptly" is the gate's CPU time, as in the matcher-budget test
  # above; $killed is asserted 0. Inputs are encoded before the measurement.
  R="$WORK/gated"; mkproject "$R"
  U="$WORK/ungated"; mkproject "$U"; rm "$U/.claude/gate.json"
  BIN="$WORK/bin"; mkdir -p "$BIN"
  local t p i deep="" bound=10000
  for t in bash date mkdir git cat readlink dirname basename ls chmod grep sed wc tr head env; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$BIN/$t"
  done
  [ ! -e "$BIN/jq" ]
  nojq_gate() { env -i HOME="$FAKE_HOME" PATH="$BIN" "$HOOKS/gate-tracked-edit.sh"; }
  measured() {  # <want> <input-file> <command...>
    local want="$1"; shift
    _cpu_run "$@"
    echo "$2 $1: status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
    [ "$killed" -eq 0 ] && [ "$status" -eq "$want" ] && [ "$cpu" -lt "$bound" ]
  }

  # 1 MB of Write content BEFORE file_path, full of quotes, backslashes and
  # escaped look-alike path keys
  awk -v g="$R/home/hooks/y" 'BEGIN { for (i = 0; i < 16000; i++) printf "a\"b\\c \"file_path\":\"%s\" ", g }' >"$WORK/pad"
  for p in "$R" "$U"; do
    jq -cn --rawfile c "$WORK/pad" --arg p "$p/docs/new.md" \
      '{tool_name:"Write",tool_input:{content:$c,file_path:$p}}' >"$WORK/in-$(basename "$p").json"
  done
  [ "$(wc -c <"$WORK/in-gated.json")" -gt 1000000 ]
  measured 2 "$WORK/in-gated.json" nojq_gate        # a gated project: denied
  grep -qF "jq is not on PATH" <<<"$output"
  measured 0 "$WORK/in-ungated.json" nojq_gate      # parsed in full, not capped
  grep -qF "jq is not on PATH" <<<"$output"

  # a path of ~100 KB: refused unresolved, with jq and without
  for (( i = 0; i < 50000; i++ )); do deep="${deep}a/"; done
  gate_input Write "$R/docs/${deep}x.md" >"$WORK/long.json"
  measured 2 "$WORK/long.json" "$HOOKS/gate-tracked-edit.sh"
  [[ "$output" == *"longer than 4096 bytes"* ]]
  measured 2 "$WORK/long.json" nojq_gate
  run jq -se '[.[] | select(.event == "deny") | .reason]
              | any(test("longer than 4096 bytes")) and any(test("past what the jq-free parser judges"))' "$LOG"
  [ "$status" -eq 0 ]

  # just under the cap, thousands of not-yet-existing components: judged in full
  deep="${deep:0:3900}"
  gate_input Write "$R/docs/${deep}x.md" >"$WORK/under.json"
  measured 0 "$WORK/under.json" "$HOOKS/gate-tracked-edit.sh"
  gate_input Write "$R/home/${deep}x.md" >"$WORK/under.json"
  measured 2 "$WORK/under.json" "$HOOKS/gate-tracked-edit.sh"
}

# @falsifies hook:gate-tracked-edit
@test "REQ-478: without jq all the path fields of one call cost no more to judge than one path, however many there are (AB#986)" {
  # Without jq EVERY path field of the call is resolved, at a cost that grows
  # with its length, and a hook the harness kills on its timeout lets the edit
  # through. So the fields are capped in number and in total bytes, as much as
  # one path: past either the call is refused at once, and up to them it is
  # judged in full within one path's cost. CPU time, under every bash the hook
  # may run under; $killed is asserted 0. The fields are not-yet-existing deep
  # paths, the costliest to resolve, in a project that declares nothing, so a
  # call that is judged is allowed and one that is refused is not.
  U="$WORK/ungated"; mkproject "$U"; rm "$U/.claude/gate.json"
  BIN="$WORK/bin"; mkdir -p "$BIN"
  local t p b k n len s deep="" keys=(file_path notebook_path path path)
  for t in date mkdir git cat readlink dirname basename ls chmod grep sed wc tr head env; do
    p="$(command -v "$t" 2>/dev/null)" && ln -sf "$p" "$BIN/$t"
  done
  nojq_gate() { env -i HOME="$FAKE_HOME" PATH="$BIN" "$HOOKS/gate-tracked-edit.sh"; }
  for (( k = 0; k < 2100; k++ )); do deep="${deep}a/"; done
  # fields <count> <bytes> — a Write carrying <count> path fields of <bytes> each
  fields() {
    printf '{"tool_name":"Write","tool_input":{"content":"x"'
    for (( k = 0; k < $1; k++ )); do
      s="$U/docs/m$k/$deep"; s="${s:0:$(($2 - 5))}"
      printf ',"%s":"%s/x.md"' "${keys[k % 4]}" "${s%/}"
    done
    printf '}}'
  }
  fields 4 4096 >"$WORK/over.json"     # the most fields, each at the path cap
  fields 4 1024 >"$WORK/at.json"       # the most fields, at the total cap
  fields 5 64 >"$WORK/many.json"       # one field too many
  [ "$(grep -o '/x\.md"' "$WORK/over.json" | wc -l | tr -d ' ')" -eq 4 ]
  for b in $(_bashes); do
    ln -sf "$b" "$BIN/bash"
    for n in over many; do
      _cpu_run "$WORK/$n.json" nojq_gate
      echo "$b $n: status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
      [ "$killed" -eq 0 ]
      [ "$status" -eq 2 ]
      [[ "$output" == *"path fields over 4096 bytes together"* ]]
      [ "$cpu" -lt 2000 ]
    done
    _cpu_run "$WORK/at.json" nojq_gate
    echo "$b at: status=$status cpu=${cpu}ms wall=${wall}s killed=$killed"
    [ "$killed" -eq 0 ]
    [ "$status" -eq 0 ]
    [[ "$output" == *"jq is not on PATH"* ]]
    [ "$cpu" -lt 10000 ]
  done
}

@test "REQ-478: a NotebookEdit is gated like any other edit" {
  R="$WORK/gated"
  mkproject "$R"

  run bash -c "printf '{\"tool_name\":\"NotebookEdit\",\"tool_input\":{\"notebook_path\":\"$R/home/a.ipynb\"}}' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 2 ]

  run jq -e 'select(.path == "home/a.ipynb") | .event == "deny"' "$LOG"
  [ "$status" -eq 0 ]
}

@test "REQ-478: the settings wire NotebookEdit into the gate's matcher" {
  run jq -e '[.hooks.PreToolUse[] | select(.hooks[].command | test("gate-tracked-edit"))]
             | .[0].matcher | test("NotebookEdit")' "${REPO_ROOT}/home/settings.base.json"
  [ "$status" -eq 0 ]
}

@test "the hooks contain no bash 4+ construct (macOS /bin/bash is 3.2 and fails OPEN on one)" {
  run grep -rnE '^[^#]*(declare|local|typeset)[[:space:]]+-[A-Za-z]*A|^[^#]*(mapfile|readarray)[[:space:]]' \
    "${REPO_ROOT}/home/hooks"
  [ "$status" -ne 0 ]
}

@test "REQ-478: a file_path containing a newline fails CLOSED" {
  # `read` splits on the first line, so the tail of such a path silently
  # vanished and a protected path reduced to an unprotected prefix.
  R="$WORK/gated"
  mkproject "$R"
  json="$(jq -Rn --arg p "$R/home/hooks/x.sh
/tmp/decoy" '{tool_name:"Edit", tool_input:{file_path:$p}}')"

  run bash -c "printf '%s' '$json' | '$HOOKS/gate-tracked-edit.sh'"
  [ "$status" -eq 2 ]
  grep -qF "could not be safely resolved" <<<"$output"

  run jq -e 'select(.event == "deny") | .reason | test("newline")' "$LOG"
  [ "$status" -eq 0 ]
}

@test "the shipped settings deny edit-tool writes to the governance layer's own state" {
  # One ungated Edit of the generated settings.json, an installed hook, or the
  # evidence log would disable every gate here — and the log that would have
  # recorded it. One Edit(<path>) rule per path covers every file-editing tool
  # (Write and MultiEdit included); validate-config.sh refuses the dead
  # Write/MultiEdit/NotebookEdit(<path>) form (AB#766, tests in req-481.bats).
  for entry in \
    'Edit(//**/.claude/settings.json)' \
    'Edit(//**/.claude/hooks/**)' \
    'Edit(//**/.claude/gate-log.jsonl)'
  do
    run jq -e --arg e "$entry" '.permissions.deny | index($e)' "${REPO_ROOT}/home/settings.base.json"
    [ "$status" -eq 0 ] || { echo "missing deny entry: $entry"; return 1; }
  done
}
