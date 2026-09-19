#!/usr/bin/env bash
# validate-config.sh — lint the shareable config so a release can't ship broken files.
#   1. every *.json example (and .claude/gate.json) parses as JSON
#   2. every agent definition, and every skill, has YAML frontmatter with at
#      least name + description
#   3. any model:/effort: value an agent declares is one the loader accepts
#   4. the README agent tree lists exactly the agents that exist on disk, and the
#      generated component inventory between the components: markers is current
#   5. the shipped permission source (home/settings.base.json) still carries its
#      security content and no machine-local keys, and the transitional root
#      settings.json copy matches it
#   6. every agent the dispatch tables route to exists on disk
#   7. home/CLAUDE.md stays under its line cap — the shrink is one-way
#   8. every hook is executable, syntactically valid and shellcheck-clean
#
# Why the last four are gates rather than conventions: every governance rule in
# this harness is either a gate at the moment of action or an invariant about
# the harness's own configuration, and an invariant nobody checks decays exactly
# like the prose it replaced. The observed decay modes are all listed above —
# guidance documents growing back after a shrink, dispatch tables naming agents
# that no longer exist, enforcement scripts present but not executable,
# machine-local keys creeping back into shared settings.
#
# Exits non-zero (and lists each problem) if anything fails. Used by CI.
#
# Usage: validate-config.sh [--fix]
#   --fix   rewrite the generated README component inventory in place instead of
#           only reporting that it has drifted.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
fail=0
fix=0

# home/CLAUDE.md is read in full at the start of every session in every project,
# so its length is a budget, not a preference. Phase 3 shrank it from prose
# governance to a pointer list; this cap is what stops it growing back.
CLAUDE_MD_MAX_LINES=60

for arg in "$@"; do
  case "$arg" in
    --fix) fix=1 ;;
    -h|--help) sed -n '2,28p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

# jq is not a convenience here: every governance hook parses its stdin with it,
# and without jq on PATH the hooks allow everything AND cannot record that they
# did. Treat a missing jq as a broken harness, not a missing nicety.
echo "== Prerequisites =="
if command -v jq >/dev/null 2>&1; then
  echo "ok:   jq is available ($(jq --version 2>/dev/null))"
else
  echo "FAIL: jq is not on PATH — the governance hooks would be inert and this linter cannot run"
  fail=1
fi

echo "== JSON =="
# Examples live at the repo root (legacy) and under home/ (projected config).
# .claude/gate.json is the repo's own protected-path declaration: the gate fails
# OPEN when it cannot parse it, so a typo there silently disables the gate
# rather than announcing itself. That makes its syntax a CI concern.
for f in ./*.example.json home/*.example.json home/settings.base.json .claude/gate.json; do
  [ -e "$f" ] || continue
  if jq empty "$f" >/dev/null 2>&1; then
    echo "ok:   $f"
  else
    echo "FAIL: $f is not valid JSON"
    fail=1
  fi
done

# home/settings.base.json is the file every machine installs its permissions
# from, so its security content is a gate, not a convention. The root
# settings.json is a transitional REAL-FILE copy (never a symlink: ~/.claude is
# still the whole-repo symlink until install.sh has run, and Claude Code writes
# settings.json through it — a symlink would let a routine settings write land
# in the tracked base and be committed by the next `git add -A`).
echo "== Shipped settings (home/settings.base.json) =="
base="home/settings.base.json"
if [ ! -f "$base" ]; then
  echo "FAIL: $base not found"
  fail=1
else
  # Machine-local keys must never appear in the shared base — they belong in
  # the untracked ~/.claude/settings.machine.json overlay.
  #
  # statusLine is deliberately NOT in this list. It is command-executing
  # ({"type":"command","command":…}), so it is barred from the OVERLAY (see
  # MACHINE_KEY_ALLOWLIST in install.sh) but perfectly fine here, where it is
  # tracked and reviewed. The two lists are not complements: the overlay's is
  # "inert data a machine may vary", this one is "machine-varying keys that must
  # not be shared".
  for key in model effortLevel tui; do
    if jq -e "has(\"$key\")" "$base" >/dev/null 2>&1; then
      echo "FAIL: $base contains machine-local key '$key' (belongs in settings.machine.json)"
      fail=1
    fi
  done

  if [ "$(jq '.permissions.deny | length' "$base" 2>/dev/null || echo 0)" -gt 0 ]; then
    echo "ok:   $base permissions.deny is non-empty"
  else
    echo "FAIL: $base permissions.deny is empty — the shipped config would deny nothing"
    fail=1
  fi

  # EVERY deny entry is enumerated, not a sample. A partial list meant the
  # un-listed rules (all the Write/Edit sides of .ssh/.aws/.claude.json, and the
  # relative secrets.env rules) could be dropped silently while the gate stayed
  # green — exfiltration is a Read problem, but tampering is a Write one and was
  # ungated. Add the entry here whenever you add it to the base.
  #
  # The last six entries protect the governance layer's own state: the generated
  # settings.json (which wires the hooks up), the installed hooks themselves, and
  # the evidence log. Without them a single ungated Edit disables every gate in
  # this repo, and the log that would have recorded it.
  while IFS= read -r want; do
    if jq -e --arg w "$want" '.permissions.deny | index($w)' "$base" >/dev/null 2>&1; then
      echo "ok:   $base denies $want"
    else
      echo "FAIL: $base is missing required deny entry: $want"
      fail=1
    fi
  done <<'DENY'
Bash(sudo:*)
Read(//**/.claude/secrets.env)
Write(//**/.claude/secrets.env)
Edit(//**/.claude/secrets.env)
Read(secrets.env)
Write(secrets.env)
Edit(secrets.env)
Read(//**/.ssh/**)
Write(//**/.ssh/**)
Edit(//**/.ssh/**)
Read(//**/.aws/**)
Write(//**/.aws/**)
Edit(//**/.aws/**)
Read(//**/.claude.json)
Write(//**/.claude.json)
Edit(//**/.claude.json)
Write(//**/.claude/settings.json)
Edit(//**/.claude/settings.json)
Write(//**/.claude/hooks/**)
Edit(//**/.claude/hooks/**)
Write(//**/.claude/gate-log.jsonl)
Edit(//**/.claude/gate-log.jsonl)
DENY

  while IFS= read -r want; do
    if jq -e --arg w "$want" '.permissions.ask | index($w)' "$base" >/dev/null 2>&1; then
      echo "ok:   $base asks before $want"
    else
      echo "FAIL: $base is missing required ask entry: $want"
      fail=1
    fi
  done <<'ASK'
Bash(gh pr merge:*)
Bash(az boards work-item delete:*)
Bash(git push --force:*)
Bash(git push --force-with-lease:*)
ASK

  if jq -e '.hooks.PreToolUse | type == "array" and length > 0' "$base" >/dev/null 2>&1; then
    echo "ok:   $base defines a hooks.PreToolUse block"
  else
    echo "FAIL: $base has no hooks.PreToolUse block — the shipped hooks would not run"
    fail=1
  fi
fi

echo "== Transitional root settings.json mirrors the base =="
if [ -L "settings.json" ]; then
  echo "FAIL: settings.json is a symlink — it must be a real file, or a settings write"
  echo "      through the still-symlinked ~/.claude lands in the tracked base"
  fail=1
elif [ ! -f "settings.json" ]; then
  echo "FAIL: settings.json not found"
  fail=1
elif cmp -s "settings.json" "$base"; then
  echo "ok:   settings.json is byte-identical to $base"
else
  echo "FAIL: settings.json and $base have drifted apart"
  echo "      fix with: cp $base settings.json"
  echo "      NEVER copy the other direction — the root settings.json is the file a"
  echo "      still-symlinked ~/.claude writes through, so copying it back would import"
  echo "      runtime mutations (and any weakened permissions) into the tracked base."
  fail=1
fi

echo "== Process profiles =="
# Validate default profile
f="scripts/boards/default-process.json"
if [ -f "$f" ]; then
  if jq empty "$f" >/dev/null 2>&1; then
    # Check required keys
    missing_keys=()
    for key in workItemTypes fields states readyTag; do
      if ! jq -e ".$key" "$f" >/dev/null 2>&1; then
        missing_keys+=("$key")
      fi
    done
    if [ ${#missing_keys[@]} -eq 0 ]; then
      echo "ok:   $f"
    else
      echo "FAIL: $f missing keys: ${missing_keys[*]}"
      fail=1
    fi
  else
    echo "FAIL: $f is not valid JSON"
    fail=1
  fi
else
  echo "FAIL: $f not found"
  fail=1
fi

# Validate repo-specific profile if present
if [ -f "board-process.json" ]; then
  f="board-process.json"
  if jq empty "$f" >/dev/null 2>&1; then
    # Check required keys
    missing_keys=()
    for key in workItemTypes fields states readyTag; do
      if ! jq -e ".$key" "$f" >/dev/null 2>&1; then
        missing_keys+=("$key")
      fi
    done
    if [ ${#missing_keys[@]} -eq 0 ]; then
      echo "ok:   $f"
    else
      echo "FAIL: $f missing keys: ${missing_keys[*]}"
      fail=1
    fi
  else
    echo "FAIL: $f is not valid JSON"
    fail=1
  fi
fi

echo "== Agent frontmatter =="
while IFS= read -r -d '' f; do
  ferr=0
  if [ "$(head -n1 "$f")" != "---" ]; then
    echo "FAIL: $f missing opening '---' frontmatter fence"
    ferr=1
  fi
  # frontmatter = lines between the first '---' and the next '---'
  fm="$(awk 'NR==1 && $0=="---"{infm=1; next} infm && /^---[[:space:]]*$/{exit} infm{print}' "$f")"
  for key in name description; do
    if ! grep -qE "^${key}:" <<<"$fm"; then
      echo "FAIL: $f frontmatter missing '${key}:'"
      ferr=1
    fi
  done
  # An invalid model:/effort: only WARNS in the loader and is then silently
  # dropped (the agent falls back to inherit), so a typo degrades review depth
  # with no visible error. Fail loudly here instead.
  model="$(grep -E '^model:' <<<"$fm" | head -n1 | cut -d: -f2- | tr -d ' ')"
  if [ -n "$model" ] && ! grep -qxE 'opus|sonnet|haiku|fable|inherit|claude-[a-z0-9-]+' <<<"$model"; then
    echo "FAIL: $f has unrecognised model '$model' (use an alias: opus|sonnet|haiku|fable, 'inherit', or a full claude-* id)"
    ferr=1
  fi
  effort="$(grep -E '^effort:' <<<"$fm" | head -n1 | cut -d: -f2- | tr -d ' ')"
  if [ -n "$effort" ] && ! grep -qxE 'low|medium|high|xhigh|max|[0-9]+' <<<"$effort"; then
    echo "FAIL: $f has invalid effort '$effort' (valid: low|medium|high|xhigh|max or an integer)"
    ferr=1
  fi
  if [ "$ferr" -eq 0 ]; then
    echo "ok:   $f"
  else
    fail=1
  fi
done < <(find home/agents -name '*.md' -print0)

# A skill without frontmatter is invisible: Claude Code discovers skills by
# their name/description, so a SKILL.md missing either is installed, inert, and
# silently never invoked — the same failure as a dispatch table naming an agent
# that does not exist, one level down. Phase 4 moves processes out of CLAUDE.md
# and into skills, which makes this the load-bearing check for all of them.
echo "== Skill frontmatter =="
skills_found=0
while IFS= read -r -d '' f; do
  skills_found=$((skills_found + 1))
  serr=0
  if [ "$(head -n1 "$f")" != "---" ]; then
    echo "FAIL: $f missing opening '---' frontmatter fence"
    serr=1
  fi
  fm="$(awk 'NR==1 && $0=="---"{infm=1; next} infm && /^---[[:space:]]*$/{exit} infm{print}' "$f")"
  for key in name description; do
    if ! grep -qE "^${key}:" <<<"$fm"; then
      echo "FAIL: $f frontmatter missing '${key}:'"
      serr=1
    fi
  done
  if [ "$serr" -eq 0 ]; then
    echo "ok:   $f"
  else
    fail=1
  fi
done < <(find home/skills -name 'SKILL.md' -print0 2>/dev/null)
# Every skill directory must actually contain a SKILL.md, or it projects into
# ~/.claude/skills as a directory Claude Code cannot see.
while IFS= read -r -d '' d; do
  if [ ! -f "$d/SKILL.md" ]; then
    echo "FAIL: $d has no SKILL.md — it would install as an undiscoverable skill"
    fail=1
  fi
done < <(find home/skills -mindepth 1 -maxdepth 1 -type d -print0 2>/dev/null)
[ "$skills_found" -gt 0 ] || echo "note: no skills found under home/skills/"

# These agents are installed into EVERY project, so a bare "#1282" in an agent
# file is not merely unhelpful elsewhere — it silently resolves to a DIFFERENT
# issue in whatever repo the agent is running in. Portable instructions must not
# carry issue numbers from one project. Keep the lesson, drop the number (or
# fully qualify it as owner/repo#N); the project-specific incident log belongs in
# that project's own .claude/CLAUDE.md. Fenced code blocks are exempt so worked
# examples can still show "#123 Fix login timeout".
#
# The scan covers everything that ships to a project — agents, skills, hooks and
# the global CLAUDE.md — not just agents/: a rule that only holds for the subset
# of the harness that existed when the rule was written is not an invariant.
PORTABLE_PATHS=(home/agents home/skills home/hooks home/CLAUDE.md templates)
echo "== Portable config: no project-specific issue refs =="
refs=0
while IFS= read -r -d '' f; do
  hits="$(awk 'BEGIN{fence=0} /^[[:space:]]*```/{fence=!fence; next} !fence && /(^|[^A-Za-z0-9_\/])#[0-9]{2,}/{print NR": "$0}' "$f")"
  if [ -n "$hits" ]; then
    while IFS= read -r h; do
      echo "FAIL: $f:$h"
    done <<<"$hits"
    refs=1
  fi
done < <(find "${PORTABLE_PATHS[@]}" -type f \( -name '*.md' -o -name '*.sh' \) -print0)
if [ "$refs" -eq 0 ]; then
  echo "ok:   no bare issue refs in ${PORTABLE_PATHS[*]}"
else
  echo "      ^ portable config must not cite another project's issue numbers."
  fail=1
fi

# These agents install into every project — a Java backend and a React frontend get
# the same files a Flutter app does. An agent that assumes one stack ("run
# `flutter test`", "the Firestore rules") is wrong everywhere else, and wrong in a
# way that reads as authoritative. Keep the LESSON, drop the stack: say "the
# project's data-access rules", "boot the service container", "the release
# channel's secret-injection mechanism". A line that deliberately lists several
# stacks as examples can opt out with a trailing <!-- stack-list --> marker.
echo "== Portable config: no single-stack assumptions =="
stack=0
while IFS= read -r -d '' f; do
  hits="$(grep -niE 'turrar|pokerslice|firestore|firebase|pubspec|riverpod|cocoapods|xcode|gradle|flutter|dart-define|\bAVD\b' "$f" | grep -v 'stack-list' || true)"
  if [ -n "$hits" ]; then
    while IFS= read -r h; do echo "FAIL: $f:$h"; done <<<"$hits"
    stack=1
  fi
done < <(find "${PORTABLE_PATHS[@]}" -type f \( -name '*.md' -o -name '*.sh' \) -print0)
if [ "$stack" -eq 0 ]; then
  echo "ok:   no single-stack assumptions in ${PORTABLE_PATHS[*]}"
else
  echo "      ^ these files ship to every project; describe the concept, not one stack."
  fail=1
fi

# The hand-written README agent tree was reconciled with disk by this script
# until the generated component inventory below took over: that inventory covers
# agents, hooks AND skills, is regenerated rather than hand-kept, and fails the
# same way on drift. Two hand-maintained inventories of the same thing is one
# too many, so the tree no longer lists individual agents — and this check must
# not come back, or the ASCII art becomes a second source of truth again.
echo "== README agent tree (superseded by the generated inventory) =="
if sed -n '/^│   ├── agents\//,/^│   ├── hooks\//p' README.md | grep -qE '[a-z-]+\.md'; then
  echo "FAIL: the README structure tree lists individual agent files again."
  echo "      Agents are enumerated by the generated component inventory; keep the tree structural."
  fail=1
else
  echo "ok:   README structure tree stays structural; agents come from the generated inventory"
fi

# The README's component inventory is GENERATED between markers. A hand-kept
# list of what ships is a list that is wrong within two PRs; regenerating it and
# failing on the diff makes "the docs describe the harness" an invariant instead
# of an intention. Run `bash scripts/validate-config.sh --fix` to resync.
# shellcheck disable=SC2016  # the backticks here are markdown, not substitution
render_components() {
  local f d
  printf '<!-- components:begin -->\n'
  printf '<!-- Generated by `bash scripts/validate-config.sh --fix`. Do not edit by hand. -->\n'
  printf '\n**Agents** (`home/agents/`) — dispatched by classification\n\n'
  while IFS= read -r f; do
    printf -- '- `%s`\n' "${f#home/agents/}"
  done < <(find home/agents -name '*.md' | LC_ALL=C sort)
  printf '\n**Hooks** (`home/hooks/`) — governance mechanisms, wired in `settings.base.json`\n\n'
  while IFS= read -r f; do
    printf -- '- `%s`\n' "${f#home/hooks/}"
  done < <(find home/hooks -name '*.sh' | LC_ALL=C sort)
  printf '\n**Skills** (`home/skills/`) — processes, invoked by name\n\n'
  while IFS= read -r d; do
    printf -- '- `%s`\n' "${d#home/skills/}"
  done < <(find home/skills -mindepth 1 -maxdepth 1 -type d | LC_ALL=C sort)
  printf '<!-- components:end -->\n'
}

echo "== README component inventory (generated) =="
if ! grep -qx '<!-- components:begin -->' README.md || ! grep -qx '<!-- components:end -->' README.md; then
  echo "FAIL: README.md is missing the <!-- components:begin --> / <!-- components:end --> markers"
  fail=1
else
  current_block="$(awk '/^<!-- components:begin -->$/{f=1} f{print} /^<!-- components:end -->$/{if (f) exit}' README.md)"
  expected_block="$(render_components)"
  if [ "$current_block" = "$expected_block" ]; then
    echo "ok:   README component inventory is current"
  elif [ "$fix" -eq 1 ]; then
    tmp_block="$(mktemp)"
    tmp_readme="$(mktemp)"
    printf '%s\n' "$expected_block" >"$tmp_block"
    awk -v blockfile="$tmp_block" '
      /^<!-- components:begin -->$/ { while ((getline line < blockfile) > 0) print line; skip=1; next }
      /^<!-- components:end -->$/   { skip=0; next }
      !skip { print }
    ' README.md >"$tmp_readme" && mv "$tmp_readme" README.md
    rm -f "$tmp_block"
    echo "ok:   README component inventory regenerated (--fix)"
  else
    echo "FAIL: the README component inventory has drifted from the tree:"
    diff <(printf '%s\n' "$current_block") <(printf '%s\n' "$expected_block") \
      | sed 's/^/      /'
    echo "      fix with: bash scripts/validate-config.sh --fix"
    fail=1
  fi
fi

# A dispatch table naming an agent that does not exist routes work into a void:
# the orchestrator reports a dispatch, nothing runs, and the failure looks like
# a silent no-op rather than a missing file. Both tables that name agents are
# checked — the orchestrator's classification table and the per-agent
# specialization table in the shared consumption contract.
echo "== Dispatch tables route only to agents that exist =="
dispatch_names="$(
  {
    awk -F'|' '/^\| *Classification *\| *Agent\(s\) *\|/ {f=1; next}
               f && /^\|/ {print $3}
               f && !/^\|/ {exit}' home/agents/orchestration/orchestrator.md
    awk -F'|' '/^\| *Agent *\| *Consumes *\| *Produces *\|/ {f=1; next}
               f && /^\|/ {print $2}
               f && !/^\|/ {exit}' docs/agent-conventions.md
  } | tr ',' '\n' | tr -d ' `' | grep -vE '^-*$' | LC_ALL=C sort -u
)"
if [ -z "$dispatch_names" ]; then
  echo "FAIL: found no dispatch table to validate — the extraction has drifted from the tables"
  fail=1
else
  dispatch_missing=0
  while IFS= read -r a; do
    [ -n "$a" ] || continue
    if [ -n "$(find home/agents -name "${a}.md" -print -quit)" ]; then
      echo "ok:   dispatch target $a"
    else
      echo "FAIL: dispatch tables route to '$a', which has no file under home/agents/"
      dispatch_missing=1
    fi
  done <<<"$dispatch_names"
  [ "$dispatch_missing" -eq 0 ] || fail=1
fi

# home/CLAUDE.md is read in full at the start of every session in every project.
# Phase 3 replaced its prose governance with mechanisms (the hooks) and shrank it
# to a pointer list; without a cap it grows straight back, because adding "one
# more paragraph" is always locally reasonable.
echo "== home/CLAUDE.md line cap =="
if [ ! -f home/CLAUDE.md ]; then
  echo "FAIL: home/CLAUDE.md not found"
  fail=1
else
  claude_md_lines="$(wc -l <home/CLAUDE.md | tr -d ' ')"
  if [ "$claude_md_lines" -le "$CLAUDE_MD_MAX_LINES" ]; then
    echo "ok:   home/CLAUDE.md is $claude_md_lines lines (cap $CLAUDE_MD_MAX_LINES)"
  else
    echo "FAIL: home/CLAUDE.md is $claude_md_lines lines, over its $CLAUDE_MD_MAX_LINES-line cap"
    echo "      Governance belongs in a mechanism (a hook, a validator check, a skill), not in"
    echo "      more prose here. Name the mechanism that replaces what you were about to add."
    fail=1
  fi
fi

# A hook that is present but not executable is worse than a missing hook: the
# settings block advertises the protection, and nothing enforces it. Same for one
# that is present, executable and syntactically broken — Claude Code sees a
# non-zero exit or none at all, and the failure mode is silent.
echo "== Hooks are executable, syntactically valid and shellcheck-clean =="
hooks_found=0
while IFS= read -r -d '' f; do
  hooks_found=$((hooks_found + 1))
  herr=0
  if [ ! -x "$f" ]; then
    echo "FAIL: $f is not executable — the hook would be wired up but never run"
    herr=1
  fi
  if ! bash -n "$f" 2>/dev/null; then
    echo "FAIL: $f is not valid bash:"
    bash -n "$f" 2>&1 | sed 's/^/      /'
    herr=1
  fi
  if command -v shellcheck >/dev/null 2>&1; then
    if ! sc_out="$(shellcheck "$f" 2>&1)"; then
      echo "FAIL: $f is not shellcheck-clean:"
      printf '%s\n' "$sc_out" | sed 's/^/      /'
      herr=1
    fi
  fi
  # bash 4+ constructs are the worst kind of bug in a hook: they are not syntax
  # errors, so `bash -n` passes, and they abort at RUNTIME. An aborted hook exits
  # non-zero-but-not-2, which Claude Code treats as "allow" — so the whole
  # governance layer fails open, silently, on any machine whose PATH resolves
  # bash before Homebrew's (macOS /bin/bash is 3.2). Verified: `declare -A` in
  # guard-default-branch.sh disabled the default-branch guard entirely there.
  # Each alternative is anchored with ^[^#]* so a line that merely DOCUMENTS the
  # forbidden construct (this very check's rationale, in home/hooks/lib.sh) is
  # not itself a violation.
  if bash4="$(grep -nE '^[^#]*(declare|local|typeset)[[:space:]]+-[A-Za-z]*A|^[^#]*(mapfile|readarray)[[:space:]]|^[^#]*\$\{[A-Za-z_][A-Za-z0-9_]*\^\^|^[^#]*\$\{[A-Za-z_][A-Za-z0-9_]*,,' "$f")"; then
    echo "FAIL: $f uses a bash 4+ construct — hooks must run on bash 3.2 (macOS /bin/bash):"
    printf '%s\n' "$bash4" | sed 's/^/      /'
    echo "      (associative arrays, mapfile/readarray and \${x^^}/\${x,,} abort at runtime there,"
    echo "       and an aborted hook fails OPEN. Use scalars, read -a, and tr instead.)"
    herr=1
  fi
  # "${arr[@]}" on an EMPTY array is an unbound-variable fatal under `set -u` on
  # bash 3.2 — same silent fail-open. The ${arr[@]+"${arr[@]}"} form is safe.
  if unsafe="$(grep -nE 'in[[:space:]]+"\$\{[A-Za-z_][A-Za-z0-9_]*\[@\]\}"' "$f")"; then
    echo "FAIL: $f expands \"\${arr[@]}\" directly; on bash 3.2 with 'set -u' an empty array is fatal:"
    printf '%s\n' "$unsafe" | sed 's/^/      /'
    echo "      use \${arr[@]+\"\${arr[@]}\"} instead."
    herr=1
  fi
  [ "$herr" -eq 0 ] && echo "ok:   $f"
  [ "$herr" -eq 0 ] || fail=1
done < <(find home/hooks -name '*.sh' -print0)
if [ "$hooks_found" -eq 0 ]; then
  echo "FAIL: no hooks found under home/hooks/ — the governance mechanisms are gone"
  fail=1
fi
command -v shellcheck >/dev/null 2>&1 || echo "note: shellcheck not installed; hook lint skipped locally (CI runs it)"

# Every hook the shipped settings wire up must exist and be executable, and every
# hook that exists should be wired up — an unreferenced hook is a mechanism
# nobody is running.
echo "== Shipped hooks are wired into home/settings.base.json =="
wired="$(jq -r '[.hooks[]?[]?.hooks[]?.command] | .[]' home/settings.base.json 2>/dev/null \
  | sed 's#.*/##' | LC_ALL=C sort -u)"
on_disk="$(find home/hooks -name '*.sh' -exec basename {} \; | grep -v '^lib.sh$' | LC_ALL=C sort -u)"
if [ "$wired" = "$on_disk" ]; then
  echo "ok:   settings.base.json wires up exactly the hooks in home/hooks/"
else
  while IFS= read -r h; do
    [ -n "$h" ] && echo "FAIL: home/hooks/$h exists but no settings.base.json hook entry runs it"
  done < <(comm -23 <(printf '%s\n' "$on_disk") <(printf '%s\n' "$wired"))
  while IFS= read -r h; do
    [ -n "$h" ] && echo "FAIL: settings.base.json runs '$h', which is not in home/hooks/"
  done < <(comm -13 <(printf '%s\n' "$on_disk") <(printf '%s\n' "$wired"))
  fail=1
fi

# This repo's own protected-path declaration. The gate fails open on a
# declaration it cannot understand, so "well-formed" has to be checked here or
# nowhere.
echo "== Gate configuration (.claude/gate.json) =="
if [ ! -f .claude/gate.json ]; then
  echo "FAIL: .claude/gate.json not found — this repo would declare no protected paths"
  fail=1
elif jq -e '(.protected | type == "array") and (.protected | length > 0)
            and (.protected | map(type == "string") | all)' .claude/gate.json >/dev/null 2>&1; then
  echo "ok:   .claude/gate.json declares $(jq '.protected | length' .claude/gate.json) protected path patterns"
else
  echo "FAIL: .claude/gate.json needs a non-empty 'protected' array of glob strings"
  fail=1
fi

# scripts/record-verification.sh's TAP parser only recognizes a requirement ID
# when it is the test name's leading token immediately followed by a colon —
# "^(ok|not ok) N REQ-NNN:". A name like "REQ-509(a): ..." references REQ-509
# but doesn't match, so the parser's fallback silently records that requirement
# as Fail even when the test passed (AB#519: a fully green 14-test suite
# false-failed REQ-509 in the v0.28.2 release write-back this way). Catch the
# mismatch at lint time instead of in a release run.
# REQ_BATS_DIR is overridable so tests can point this check at a fixture
# directory without touching the real tests/requirements/ tree.
echo "== Test-name @verifies contract (record-verification.sh parser) =="
req_bats_dir="${REQ_BATS_DIR:-tests/requirements}"
name_contract=0
while IFS= read -r -d '' f; do
  while IFS= read -r name; do
    [ -z "$name" ] && continue
    if grep -qE 'REQ-[0-9]+' <<<"$name" && ! grep -qE '^REQ-[0-9]+:' <<<"$name"; then
      echo "FAIL: $f: test name \"$name\" references a requirement but does not lead with 'REQ-NNN:'"
      echo "      record-verification.sh's parser only matches '^(ok|not ok) N REQ-NNN:' and will silently record this requirement as Fail even when the test passes"
      name_contract=1
    fi
  done < <(grep -oE '@test "[^"]*"' "$f" | sed -E 's/^@test "//; s/"$//')
done < <(find "$req_bats_dir" -name '*.bats' -print0 2>/dev/null)
if [ "$name_contract" -eq 0 ]; then
  echo "ok:   all @verifies test names lead with 'REQ-NNN:' as record-verification.sh's parser requires"
else
  fail=1
fi

exit "$fail"
