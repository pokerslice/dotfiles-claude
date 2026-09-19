#!/usr/bin/env bash
# validate-config.sh — lint the shareable config so a release can't ship broken files.
#   1. every *.json example parses as JSON
#   2. every agent definition has YAML frontmatter with at least name + description
#   3. any model:/effort: value an agent declares is one the loader accepts
#   4. the README agent tree lists exactly the agents that exist on disk
#   5. the shipped permission source (home/settings.base.json) still carries its
#      security content, and the transitional root settings.json copy matches it
# Exits non-zero (and lists each problem) if anything fails. Used by CI.
set -uo pipefail

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
cd "$ROOT" || exit 1
fail=0

echo "== JSON =="
# Examples live at the repo root (legacy) and under home/ (projected config).
for f in ./*.example.json home/*.example.json home/settings.base.json; do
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

# These agents are installed into EVERY project, so a bare "#1282" in an agent
# file is not merely unhelpful elsewhere — it silently resolves to a DIFFERENT
# issue in whatever repo the agent is running in. Portable instructions must not
# carry issue numbers from one project. Keep the lesson, drop the number (or
# fully qualify it as owner/repo#N); the project-specific incident log belongs in
# that project's own .claude/CLAUDE.md. Fenced code blocks are exempt so worked
# examples can still show "#123 Fix login timeout".
echo "== Portable agents: no project-specific issue refs =="
refs=0
while IFS= read -r -d '' f; do
  hits="$(awk 'BEGIN{fence=0} /^[[:space:]]*```/{fence=!fence; next} !fence && /(^|[^A-Za-z0-9_\/])#[0-9]{2,}/{print NR": "$0}' "$f")"
  if [ -n "$hits" ]; then
    while IFS= read -r h; do
      echo "FAIL: $f:$h"
    done <<<"$hits"
    refs=1
  fi
done < <(find home/agents templates -name '*.md' -print0)
if [ "$refs" -eq 0 ]; then
  echo "ok:   no bare issue refs in home/agents/ or templates/"
else
  echo "      ^ portable agent files must not cite another project's issue numbers."
  fail=1
fi

# These agents install into every project — a Java backend and a React frontend get
# the same files a Flutter app does. An agent that assumes one stack ("run
# `flutter test`", "the Firestore rules") is wrong everywhere else, and wrong in a
# way that reads as authoritative. Keep the LESSON, drop the stack: say "the
# project's data-access rules", "boot the service container", "the release
# channel's secret-injection mechanism". A line that deliberately lists several
# stacks as examples can opt out with a trailing <!-- stack-list --> marker.
echo "== Portable agents: no single-stack assumptions =="
stack=0
while IFS= read -r -d '' f; do
  hits="$(grep -niE 'turrar|pokerslice|firestore|firebase|pubspec|riverpod|cocoapods|xcode|gradle|flutter|dart-define|\bAVD\b' "$f" | grep -v 'stack-list' || true)"
  if [ -n "$hits" ]; then
    while IFS= read -r h; do echo "FAIL: $f:$h"; done <<<"$hits"
    stack=1
  fi
done < <(find home/agents templates -name '*.md' -print0)
if [ "$stack" -eq 0 ]; then
  echo "ok:   no single-stack assumptions in home/agents/ or templates/"
else
  echo "      ^ these files ship to every project; describe the concept, not one stack."
  fail=1
fi

# The README agent tree drifts out of sync every time an agent is added — it has
# been hand-reconciled twice already. Make the drift a CI failure so the
# reconciliation stops depending on someone noticing.
echo "== README agent tree =="
# The range is bounded to the agents subtree inside home/ (agents/ … hooks/) so
# the .md files listed elsewhere in the tree (docs/, templates/) can't leak in.
readme_agents="$(sed -n '/^│   ├── agents\//,/^│   ├── hooks\//p' README.md \
  | grep -oE '[a-z-]+\.md' | sort -u)"
disk_agents="$(find home/agents -name '*.md' -exec basename {} \; | sort -u)"
if [ "$readme_agents" = "$disk_agents" ]; then
  echo "ok:   README lists all $(wc -l <<<"$disk_agents" | tr -d ' ') agents"
else
  while IFS= read -r a; do
    [ -n "$a" ] && echo "FAIL: home/agents/**/$a exists on disk but is missing from the README tree"
  done < <(comm -23 <(echo "$disk_agents") <(echo "$readme_agents"))
  while IFS= read -r a; do
    [ -n "$a" ] && echo "FAIL: README tree lists $a, which does not exist on disk"
  done < <(comm -13 <(echo "$disk_agents") <(echo "$readme_agents"))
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
