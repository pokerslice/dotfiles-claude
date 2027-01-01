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
#   9. the board port still hangs together: the contract document, port.sh and
#      the adapters agree on the operation set and the configuration contract,
#      every adapter declares its authority (REQ-524), every supported platform
#      has both a board-structure mapping and a setup definition (REQ-510), and
#      no platform-specific board access exists outside scripts/boards/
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
# Every named `echo "== … =="` section of THIS script, one per line, read once
# (before the cd, while BASH_SOURCE still resolves from the caller's cwd) and
# shared by every consumer — the REQ-543 gate discovery and the AB#662 claim
# trace — so the two can never disagree on what a section is. The anchor is
# WHITESPACE-TOLERANT on purpose; see the REQ-543 discovery comment below.
VC_SECTIONS="$(sed -nE 's/^[[:space:]]*echo "== (.*) =="$/\1/p' "${BASH_SOURCE[0]}")"
cd "$ROOT" || exit 1
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f home/hooks/jq-neutral.sh ] || . home/hooks/jq-neutral.sh
fail=0
fix=0

# home/CLAUDE.md is read in full at the start of every session in every project,
# so its length is a budget, not a preference. Phase 3 shrank it from prose
# governance to a pointer list; this cap is what stops it growing back.
CLAUDE_MD_MAX_LINES=60

for arg in "$@"; do
  case "$arg" in
    --fix) fix=1 ;;
    -h|--help) sed -n '2,33p' "${BASH_SOURCE[0]}"; exit 0 ;;
    *) echo "unknown option: $arg" >&2; exit 2 ;;
  esac
done

# jq is not a convenience here: every governance hook parses its stdin with it,
# and without jq on PATH the hooks allow everything AND cannot record that they
# did. Treat a missing jq as a broken harness, not a missing nicety.
echo "== Prerequisites =="
# jq_available — the SINGLE source of truth for "is jq on PATH", used by both
# the real check below AND its own negative control, so a control that
# re-implements 'type -P jq' inline instead of calling this function can
# stay green after the real check regresses (the AB#535 lesson; pr-review
# round 2 on AB#548 caught 11 controls doing exactly that retyped-copy dodge).
# `type -P` AND runs: `command -v jq` finds the neutral jq FUNCTION, and a jq
# that is found but cannot run with HOME=/dev/null (a version-manager shim that
# needs $HOME) fails every call the hooks make (AB#1054).
jq_available() { type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; }

if jq_available; then
  echo "ok:   jq is available ($(jq --version 2>/dev/null))"
elif jq_bin="$(type -P jq 2>/dev/null)" && [ -n "$jq_bin" ]; then
  echo "FAIL: jq at $jq_bin does not run with HOME=/dev/null — the governance hooks run every jq that way, so they would be inert and this linter cannot run"
  fail=1
else
  echo "FAIL: jq is not on PATH — the governance hooks would be inert and this linter cannot run"
  fail=1
fi

# Negative control: prove jq_available — the SAME function the check above
# calls — actually reports jq missing when it is, rather than the control
# retyping its own copy of 'command -v jq' that could stay green after the
# real function regresses. Overriding PATH in a subshell — never touching
# the real PATH or any file on disk — is enough to prove it.
if (PATH="/nonexistent-prereq-548-$$" jq_available); then
  echo "FAIL: negative control — jq_available reported jq present on an empty PATH; the Prerequisites gate above cannot be trusted to catch jq being missing"
  fail=1
else
  echo "ok:   negative control — jq_available reports jq missing on a PATH stripped of it, confirming the Prerequisites gate above has teeth"
fi
# ...and a jq that is FOUND but cannot run with HOME=/dev/null (a version-manager
# shim: it resolves the real jq through $HOME) is missing too (AB#1054). The
# shim is a one-line script in a scratch directory put first on PATH.
jq_shim_dir="$(mktemp -d "${TMPDIR:-/tmp}/validate-config-jqshim.XXXXXX")"
# shellcheck disable=SC2016  # the shim's own $HOME and "$@" are written, not expanded
printf '#!/bin/sh\nexec "$HOME/.fakevm/jq" "$@"\n' >"$jq_shim_dir/jq"
chmod +x "$jq_shim_dir/jq"
if (PATH="$jq_shim_dir:$PATH" jq_available); then
  echo "FAIL: negative control — jq_available reported a jq that cannot run with HOME=/dev/null as present; the Prerequisites gate above would pass a shim host"
  fail=1
else
  echo "ok:   negative control — jq_available reports a jq that is found but does not run with HOME=/dev/null as missing"
fi
rm -rf "$jq_shim_dir"

echo "== JSON =="
# Examples live at the repo root (legacy) and under home/ (projected config).
# .claude/gate.json is the repo's own protected-path declaration: the gate fails
# OPEN when it cannot parse it, so a typo there silently disables the gate
# rather than announcing itself. That makes its syntax a CI concern.
# json_file_valid <path> — the SINGLE source of truth for "is this file valid
# JSON", used by both the real loop below and its own negative control (the
# AB#535 lesson: a control that retypes its own 'jq empty' call can stay
# green after this one regresses).
json_file_valid() { jq empty "$1" >/dev/null 2>&1; }

for f in ./*.example.json home/*.example.json home/settings.base.json .claude/gate.json templates/gate.json.example; do
  [ -e "$f" ] || continue
  if json_file_valid "$f"; then
    echo "ok:   $f"
  else
    echo "FAIL: $f is not valid JSON"
    fail=1
  fi
done

# Negative control: prove json_file_valid — the SAME function the loop above
# calls — actually rejects invalid JSON, using an isolated mktemp file —
# never any tracked *.example.json — so a concurrent validate-config.sh run
# scanning the real tree can never observe it (the AB#544 lesson).
json_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-json-neg-fixture.XXXXXX")"
printf '{ invalid json' >"$json_neg_fixture"
if json_file_valid "$json_neg_fixture"; then
  echo "FAIL: negative control — json_file_valid accepted a deliberately malformed JSON fixture; the JSON gate above cannot be trusted"
  fail=1
else
  echo "ok:   negative control — json_file_valid rejects a malformed JSON fixture in an isolated mktemp file, confirming the JSON gate above has teeth"
fi
rm -f "$json_neg_fixture"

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
  # MACHINE_KEY_ALLOWLIST in install.sh). It may be set here, where it is
  # tracked and reviewed, but only after it is added to P663_ALLOWLIST (the
  # AB#663 section below), itself a reviewed change: any top-level key off that
  # allowlist fails.
  # DEFERRED: AB#865 — the same stale advice in scripts/install.sh and the
  # _comment of home/settings.machine.example.json (outside this change).
  # The two lists are not complements: the overlay's is
  # "inert data a machine may vary", this one is "machine-varying keys that must
  # not be shared".
  for key in model effortLevel tui; do
    if jq -e "has(\"$key\")" "$base" >/dev/null 2>&1; then
      echo "FAIL: $base contains machine-local key '$key' (belongs in settings.machine.json)"
      fail=1
    fi
  done

  # The checks below look entries up with jq's index(), which on a STRING does a
  # substring search — so a deny/ask list collapsed into one string would still
  # "contain" every required entry while Claude Code reads it as no list at all.
  # Shape first, then content. permission_list_is_array <file> <key> — the
  # SINGLE source of truth for that shape, used by both the real check below
  # AND its own negative control (the AB#535 lesson). A file jq cannot parse,
  # or a permissions value that is not an object, is not an array list either.
  permission_list_is_array() {
    jq -e --arg k "$2" '.permissions[$k] | type == "array"' "$1" >/dev/null 2>&1
  }
  for key in deny ask; do
    if permission_list_is_array "$base" "$key"; then
      echo "ok:   $base permissions.$key is an array"
    else
      echo "FAIL: $base permissions.$key is not an array (or the file does not parse) — the entry checks below would read a string as a substring match"
      fail=1
    fi
  done

  # Negative control: prove permission_list_is_array — the SAME function the
  # check above calls — rejects a string-typed list and accepts an array one,
  # using an isolated mktemp fixture (the AB#544 lesson).
  shape_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-shape-neg-fixture.XXXXXX")"
  printf '%s' '{"permissions":{"deny":"Bash(sudo:*) Edit(//**/.ssh/**)","ask":["Bash(gh pr merge:*)"]}}' >"$shape_neg_fixture"
  if ! permission_list_is_array "$shape_neg_fixture" deny && permission_list_is_array "$shape_neg_fixture" ask; then
    echo "ok:   negative control — permission_list_is_array rejects a string-typed deny list and accepts an array ask list in an isolated mktemp fixture, confirming the list-shape check above has teeth"
  else
    echo "FAIL: negative control — permission_list_is_array misjudged a string-typed deny list or an array ask list; the list-shape check above cannot be trusted"
    fail=1
  fi
  rm -f "$shape_neg_fixture"

  if [ "$(jq '.permissions.deny | if type == "array" then length else 0 end' "$base" 2>/dev/null || echo 0)" -gt 0 ]; then
    echo "ok:   $base permissions.deny is non-empty"
  else
    echo "FAIL: $base permissions.deny is empty — the shipped config would deny nothing"
    fail=1
  fi

  # EVERY deny entry is enumerated, not a sample. A partial list meant the
  # un-listed rules (all the Edit sides of .ssh/.aws/.claude.json, and the
  # relative secrets.env rules) could be dropped silently while the gate stayed
  # green — exfiltration is a Read problem, but tampering is a write one and was
  # ungated. Add the entry here whenever you add it to the base.
  #
  # The write side of every path is ONE Edit(<path>) entry: Claude Code matches
  # only Edit(path) rules in its file-path permission checks, and an Edit rule
  # covers every file-editing tool (Write and MultiEdit included). A path-scoped
  # Write/MultiEdit/NotebookEdit(<path>) rule is ignored for those checks
  # (AB#766), so none is listed here and the check after this list refuses one
  # in any settings file.
  #
  # The three entries after .claude.json protect the governance layer's own
  # state: the generated settings.json (which wires the hooks up), the installed
  # hooks themselves, and the evidence log. Without them a single ungated Edit
  # disables every gate in this repo, and the log that would have recorded it.
  # The final one keeps the agent from minting its own single-use bypass of the
  # runtime-currency gate (AB#698 / REQ-711) — the Operator creates that file,
  # outside the agent.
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
Edit(//**/.claude/secrets.env)
Read(secrets.env)
Edit(secrets.env)
Read(//**/.ssh/**)
Edit(//**/.ssh/**)
Read(//**/.aws/**)
Edit(//**/.aws/**)
Read(//**/.claude.json)
Edit(//**/.claude.json)
Edit(//**/.claude/settings.json)
Edit(//**/.claude/hooks/**)
Edit(//**/.claude/gate-log.jsonl)
Edit(//**/.claude/gate-override.json)
DENY

  # A path-scoped Write/MultiEdit/NotebookEdit(<path>) deny/ask rule is DEAD:
  # Claude Code matches only Edit(path) rules in file-path checks (it says so at
  # startup, once per such rule), so the entry protects nothing while reading as
  # if it did. The failure mode is not the startup noise — it is a future change
  # that adds Write(<new path>) ALONE, believing it denies writes there, and
  # ships a path with no write protection at all. The tool-wide form
  # (Write(*), MultiEdit(*), …) is not a file-path rule and is unaffected.
  #
  # Nor is a PARAMETER rule, which Claude Code does enforce: it splits the rule
  # content on the first ':' into param:value and glob-matches the value
  # against that tool-input field, skipping only the tool's own path field
  # (file_path for Write, notebook_path for NotebookEdit). So Write(content:…)
  # and NotebookEdit(cell_id:… | new_source:… | cell_type:… | edit_mode:…) are
  # live rules and are not reported. The list is EXPLICIT and mirrors Claude
  # Code's tool input schemas — a generic `ident:` pattern would also excuse a
  # dead Windows-style Write(C:/…) or a dead Write(file_path:…). MultiEdit has
  # none: its only non-path input, `edits`, is an array of objects, not a
  # string a glob can match, so every MultiEdit(<content>) is reported.
  # DEFERRED: AB#768 — Glob(path) is dead the same way (it maps to Read), but is
  # excluded here because the remedy this check prints is Edit-only. Also
  # deferred there (operator sign-off 2026-10-17): the param skip passes an
  # empty value (Write(content:)), which Claude Code treats as dead — require a
  # non-space value; live but exotic spellings are still flagged (fails safe):
  # Write( content:x) / Write(content :x) (the key is trimmed), Write(_host:…),
  # Write(device:…); no fixture exercises cell_id:/new_source:, and the
  # file_path:/notebook_path: remedy strip has no output assertion.
  #
  # Every settings file the validator reads is checked, the example included —
  # a reader copies the example's deny list verbatim — and a missing one is a
  # FAIL, as in the hook-resolvability loop over the same files below.
  #
  # dead_path_rules <file> — the SINGLE source of truth for "which deny/ask
  # entries are dead path-scoped file-tool rules", used by both the real check
  # below AND its own negative controls (the AB#535 lesson). Prints one
  # offending entry per line; empty output means none. It FAILS CLOSED: a file
  # jq cannot parse, a permissions value that is not an object, a deny/ask
  # value that is present but not an array, or a non-string entry makes it exit
  # non-zero rather than print nothing. Not every malformed shape is caught
  # here: a deny/ask of false or null, and a 0-byte file, read as clean — the
  # base's list-shape check above, the mirror check and the JSON gate backstop
  # those.
  dead_path_rules() {
    jq -r '
      def rules($k):
        (.permissions[$k] // [])
        | if type == "array" then .[] else error("permissions.\($k) is not an array") end
        | if type == "string" then . else error("a permissions.\($k) entry is not a string") end;
      if (.permissions // {} | type) != "object" then error("permissions is not an object") else . end
      | rules("deny"), rules("ask")
      | select(test("^(Write|MultiEdit|NotebookEdit)\\(.+\\)$"))
      | select(test("^[A-Za-z]+\\(\\*\\)$") | not)
      | select(test("^Write\\(content:") | not)
      | select(test("^NotebookEdit\\((cell_id|new_source|cell_type|edit_mode):") | not)
    ' "$1" 2>/dev/null
  }

  for settings_file in "$base" settings.json settings.example.json; do
    if [ ! -f "$settings_file" ]; then
      echo "FAIL: $settings_file not found — cannot verify it carries no dead path-scoped rule"
      fail=1
      continue
    fi
    if ! dead_hits="$(dead_path_rules "$settings_file")"; then
      echo "FAIL: $settings_file cannot be checked for dead path-scoped rules — it does not parse, or permissions / permissions.deny / permissions.ask is not an object / array of strings"
      fail=1
      continue
    fi
    if [ -z "$dead_hits" ]; then
      echo "ok:   $settings_file has no dead path-scoped Write/MultiEdit/NotebookEdit(...) deny/ask rule"
    else
      while IFS= read -r hit; do
        # The remedy names the PATH: an explicit path-field prefix (the dead
        # Write(file_path:<path>) / NotebookEdit(notebook_path:<path>) spelling)
        # is dropped, since Edit(file_path:…) would be a parameter rule, not a
        # path rule.
        hit_path="${hit#*(}"
        case "$hit_path" in
          file_path:*|notebook_path:*) hit_path="${hit_path#*:}" ;;
        esac
        echo "FAIL: $settings_file has dead path-scoped rule $hit — Claude Code ignores ${hit%%(*}(path) in file-path checks; use Edit($hit_path (covers all file-editing tools)"
      done <<<"$dead_hits"
      fail=1
    fi
  done

  # Negative controls: prove dead_path_rules — the SAME function the check
  # above calls — (1) reports exactly the dead rules in BOTH deny and ask
  # (Windows-style and file_path: spellings included) while passing the
  # tool-wide, Edit and enforced-parameter forms, and (2) fails closed on a
  # string-typed list, using isolated mktemp fixtures — never a tracked
  # settings file — so a concurrent validate-config.sh run can never observe
  # them (the AB#544 lesson).
  dead_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-dead-neg-fixture.XXXXXX")"
  printf '%s' '{"permissions":{"allow":["Write(*)"],"deny":["Write(*)","Edit(//**/.ssh/**)","Write(//**/.ssh/**)","Write(content:AKIA*)","Write(file_path://x)","Write(C:/secrets/**)","NotebookEdit(edit_mode:delete)"],"ask":["Edit(//**/.aws/**)","MultiEdit(//**/.aws/**)","NotebookEdit(*)","NotebookEdit(cell_type:code)"]}}' >"$dead_neg_fixture"
  dead_neg_want="$(printf '%s\n' 'Write(//**/.ssh/**)' 'Write(file_path://x)' 'Write(C:/secrets/**)' 'MultiEdit(//**/.aws/**)')"
  if dead_neg_got="$(dead_path_rules "$dead_neg_fixture")" && [ "$dead_neg_got" = "$dead_neg_want" ]; then
    echo "ok:   negative control — dead_path_rules reports exactly the dead Write/file_path:/Windows-style rules in deny and a dead MultiEdit rule in ask, passing the tool-wide, Edit and enforced Write(content:)/NotebookEdit parameter forms, in an isolated mktemp fixture, confirming the dead-rule check above has teeth"
  else
    echo "FAIL: negative control — dead_path_rules did not report exactly the fixture's four dead rules (deny and ask) while passing its live ones; the dead-rule check above cannot be trusted"
    fail=1
  fi
  printf '%s' '{"permissions":{"deny":"Write(//**/.ssh/**)"}}' >"$dead_neg_fixture"
  if dead_path_rules "$dead_neg_fixture" >/dev/null; then
    echo "FAIL: negative control — dead_path_rules exited 0 on a string-typed deny list; the dead-rule check above fails open on a malformed list"
    fail=1
  else
    echo "ok:   negative control — dead_path_rules fails closed on a string-typed deny list in an isolated mktemp fixture, confirming the dead-rule check above cannot pass a malformed list"
  fi
  rm -f "$dead_neg_fixture"

  while IFS= read -r want; do
    if jq -e --arg w "$want" '.permissions.ask | index($w)' "$base" >/dev/null 2>&1; then
      echo "ok:   $base asks before $want"
    else
      echo "FAIL: $base is missing required ask entry: $want"
      fail=1
    fi
  done <<'ASK'
Bash(gh pr merge:*)
Bash(bash scripts/forge/port.sh land_proposal:*)
Bash(bash ./scripts/forge/port.sh land_proposal:*)
Bash(scripts/forge/port.sh land_proposal:*)
Bash(./scripts/forge/port.sh land_proposal:*)
Bash(bash ~/.claude/forge/port.sh land_proposal:*)
Bash(~/.claude/forge/port.sh land_proposal:*)
Bash(bash $HOME/.claude/forge/port.sh land_proposal:*)
Bash($HOME/.claude/forge/port.sh land_proposal:*)
Bash(bash scripts/forge/queue.sh integrate:*)
Bash(bash ./scripts/forge/queue.sh integrate:*)
Bash(scripts/forge/queue.sh integrate:*)
Bash(./scripts/forge/queue.sh integrate:*)
Bash(az boards work-item delete:*)
Bash(git push --force:*)
Bash(git push --force-with-lease:*)
ASK
  # The twelve forge entries are not decoration. `Bash(gh pr merge:*)` asks
  # before a merge spelled the vendor's way — but the forge port spells the SAME
  # action `port.sh land_proposal`, which that pattern does not match. Routing
  # merges through the port would otherwise have silently removed the prompt
  # that guards the default branch, and guard-default-branch.sh does not see it
  # either (it judges git commands, and this one is a bash invocation). Every
  # spelling is listed because permission matching is prefix-based on the
  # literal command string.
  #
  # AB#516 adds the same four spellings for `queue.sh integrate`, for exactly
  # the same reason one layer up: the integration queue calls the port's
  # landing operation IN-PROCESS (it sources port.sh), so a merge driven by the
  # queue never produces a `port.sh land_proposal` command string for the
  # permission system to match. Without these entries, moving the drain onto
  # the queue would have removed the prompt a second time — the identical
  # regression, in the identical place, one refactor later. `enqueue` is
  # deliberately NOT listed: offering a change merges nothing.
  #
  # AB#639 adds the four RUNTIME spellings, because projecting the forge port to
  # ~/.claude/forge/ made a fifth, sixth and seventh path to the same action —
  # and reopened the identical hole a third time. These four are the only
  # runtime spellings a settings file CAN express: the one an onboarded project
  # actually produces is the operator's fully-expanded home directory
  # (/Users/<name>/.claude/forge/port.sh …), which differs per machine and can
  # never be enumerated here at all. That is why these entries are defence in
  # depth and NOT the fix — home/hooks/gate-forge-landing.sh is, matching on the
  # command token's BASENAME so every spelling of the path is the same call to
  # it. If that hook is ever unwired, this list silently degrades back to
  # "repo-relative only"; the hooks-wired gate below and the falsification
  # manifest are what keep it wired.

  if jq -e '.hooks.PreToolUse | type == "array" and length > 0' "$base" >/dev/null 2>&1; then
    echo "ok:   $base defines a hooks.PreToolUse block"
  else
    echo "FAIL: $base has no hooks.PreToolUse block — the shipped hooks would not run"
    fail=1
  fi
fi

echo "== Transitional root settings.json mirrors the base =="
# settings_mirror_is_symlink / settings_mirror_matches — the SINGLE source of
# truth for the two properties this gate checks, used by both the real check
# below AND their own negative controls (the AB#535 lesson: a control that
# retypes its own '[ -L ... ]'/'cmp -s' can stay green after these regress).
settings_mirror_is_symlink() { [ -L "$1" ]; }
settings_mirror_matches() { cmp -s "$1" "$2"; }

if settings_mirror_is_symlink "settings.json"; then
  echo "FAIL: settings.json is a symlink — it must be a real file, or a settings write"
  echo "      through the still-symlinked ~/.claude lands in the tracked base"
  fail=1
elif [ ! -f "settings.json" ]; then
  echo "FAIL: settings.json not found"
  fail=1
elif settings_mirror_matches "settings.json" "$base"; then
  echo "ok:   settings.json is byte-identical to $base"
else
  echo "FAIL: settings.json and $base have drifted apart"
  echo "      fix with: cp $base settings.json"
  echo "      NEVER copy the other direction — the root settings.json is the file a"
  echo "      still-symlinked ~/.claude writes through, so copying it back would import"
  echo "      runtime mutations (and any weakened permissions) into the tracked base."
  fail=1
fi

# Negative controls: prove settings_mirror_matches / settings_mirror_is_symlink
# — the SAME functions the check above calls — actually fire, using an
# isolated mktemp dir — never settings.json or home/ — so a concurrent
# validate-config.sh run can never observe these fixtures (the AB#544
# lesson).
mirror_neg_dir="$(mktemp -d "${TMPDIR:-/tmp}/validate-config-mirror-neg-dir.XXXXXX")"
printf '{"a":1}' >"$mirror_neg_dir/base.json"
printf '{"a":2}' >"$mirror_neg_dir/mirror.json"
if settings_mirror_matches "$mirror_neg_dir/mirror.json" "$mirror_neg_dir/base.json"; then
  echo "FAIL: negative control — settings_mirror_matches reported two deliberately different fixture files as identical; the mirror-drift check above cannot be trusted"
  fail=1
else
  echo "ok:   negative control — settings_mirror_matches catches drift between two isolated mktemp fixture files, confirming the mirror-drift check above has teeth"
fi
(cd "$mirror_neg_dir" && ln -s base.json symlink.json)
if settings_mirror_is_symlink "$mirror_neg_dir/symlink.json"; then
  echo "ok:   negative control — settings_mirror_is_symlink catches a symlinked fixture, confirming the settings.json symlink check above has teeth"
else
  echo "FAIL: negative control — settings_mirror_is_symlink did not detect a deliberately symlinked fixture; the settings.json symlink check above cannot be trusted"
  fail=1
fi
rm -rf "$mirror_neg_dir"

echo "== Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663) =="
# AB#663 (REQ-383, supply chain): a plugin is code and content that runs in
# every session, fetched from a marketplace, and no shape of these settings is
# known to pin one at runtime (Claude Code 2.1.316 clones a marketplace with
# `git clone --branch <ref>`, which takes no commit sha, and ignores a declared
# source for its reserved marketplace names). So the shared settings ship NO
# plugin and NO marketplace, with no pinned opt-in; re-allowing one waits on
# AB#863, which must first prove runtime sha pinning.
#
# A list of refused keys cannot keep up with Claude Code: it reads
# additionalMarketplaces as extraKnownMarketplaces, and an `env` block can set
# CLAUDE_CODE_PLUGIN_DIRS, which loads a plugin folder enabled with no
# enabledPlugins entry. So this section is an ALLOWLIST of top-level keys.
# P663_ALLOWLIST below is its one copy; adding a key to it is a reviewed change
# to this script, and whoever adds one must first check that the key cannot
# enable a plugin, add a marketplace, set the environment or add a directory
# whose settings Claude Code reads. For each shared settings file below (the
# root settings.json is read directly, not only through the mirror section
# above), each of these is one FAIL naming the file and the key:
#   - a top-level key not on the allowlist for that file, whatever its value
#     (enabledPlugins, extraKnownMarketplaces, additionalMarketplaces and env
#     carry a message saying why they are refused; enabledPlugins fails even
#     when empty or set to false: it is simply not allowed);
#   - syncClaudeAiPlugins absent, or anything but literal false: Claude Code
#     syncs plugins from the user's claude.ai account and loads them in every
#     session unless this is false;
#   - syncClaudeAiSkills absent, or anything but literal false: the same
#     channel for skills (AB#664, SR-12 of the AB#663 security review) — a
#     claude.ai-synced skill lands in ~/.claude/skills/synced and loads in
#     every session. This key is what closes that channel; the external-skills
#     allowlist scripts/install.sh enforces (shipped empty, so `synced` is
#     unlisted and fails at the top rung) is only the install-time backstop;
#   - permissions.additionalDirectories present: Claude Code reads
#     enabledPlugins and marketplace declarations from the .claude settings of
#     an --add-dir directory, and a directory added through this key was not
#     shown to be treated differently, so the shared settings add none;
#   - a permissions value that is not an object: the section reads inside
#     permissions, so a shape it cannot read fails rather than being skipped;
#   - a file that is missing, unreadable, empty, holds more than one JSON
#     document, does not parse, or whose top level is not an object (the FAIL
#     quotes jq's own message).
# Before any file is judged, one built-in fixture per branch above is run
# through the same function: if jq is missing, broken or incompatible, or
# misjudges any one branch, that is one tool-failure FAIL, not a
# malformed-settings FAIL, and no file is passed. jq's stderr is kept apart
# from its output and quoted only when jq fails, so a warning from a working jq
# is never read as a violation. A name or value printed in a FAIL line is
# escaped and capped at 200 characters, with a visible truncation marker.
# SCOPE: a settings gate on these three files, not a runtime guarantee.
# Managed settings, a project's own .claude/settings*.json, --settings,
# --add-dir, the operator's machine overlay, hook commands and a plugin an
# operator installs by hand are outside it (docs/security.md).
#
# P663_ALLOWLIST — "*" applies to every shared settings file; a file name adds
# keys for that file only.
# DEFERRED: AB#865 — install.sh keeps its own machine-overlay key list
# (MACHINE_KEY_ALLOWLIST); the two have no shared source.
P663_ALLOWLIST='{"*": ["hooks", "permissions", "sandbox", "skipWorkflowUsageWarning", "syncClaudeAiPlugins", "syncClaudeAiSkills", "thinking"], "settings.example.json": ["model"]}'
# The one copy of each message the jq program prints, used by it and by the
# probe's expectations.
P663_NOT_ALLOWED='is a top-level key not on the shared-settings allowlist'
P663_GENERIC='adding a key is a reviewed change to validate-config.sh'
P663_SYNC_ABSENT='syncClaudeAiPlugins is absent: the shared settings set it to false, so no claude.ai-synced plugin loads'
P663_SYNC_NOT_FALSE='not false: the shared settings set it to false, so no claude.ai-synced plugin loads'
P663_SKILLS_SYNC_ABSENT='syncClaudeAiSkills is absent: the shared settings set it to false, so no claude.ai-synced skill loads'
P663_SKILLS_SYNC_NOT_FALSE='not false: the shared settings set it to false, so no claude.ai-synced skill loads'
P663_ADD_DIR='permissions.additionalDirectories is present: a directory added through it can bring its own .claude settings, plugins and marketplaces included'
P663_PERMS_NOT_OBJECT='not object: this section reads inside permissions to find an added directory, so a shape it cannot read fails'

# plugin_settings_violations <file> — the SINGLE source of truth for this gate,
# used by the probe and the check below and by tests/requirements/ab-663-*.bats.
# <file> selects the allowlist entry. Reads ONE settings document on stdin as
# data (jq never evaluates it), prints one violation per line on stdout (empty
# = clean), and exits non-zero, with jq's error on stderr, on input it cannot
# judge. Untrusted names and values are printed through `show`: tojson (so a
# control character cannot start a line), then every code point from DEL up as
# a \u escape, so a C1, bidi, zero-width or line-separator character cannot
# disguise a line either: the output is plain ASCII. The escaped text is capped
# at 200 characters, and a longer one ends in "...[truncated]".
plugin_settings_violations() {
  jq -rn --arg file "$1" --argjson allow "$P663_ALLOWLIST" \
    --arg notallowed "$P663_NOT_ALLOWED" --arg generic "$P663_GENERIC" \
    --arg syncabsent "$P663_SYNC_ABSENT" --arg syncnotfalse "$P663_SYNC_NOT_FALSE" \
    --arg skillsabsent "$P663_SKILLS_SYNC_ABSENT" --arg skillsnotfalse "$P663_SKILLS_SYNC_NOT_FALSE" \
    --arg adddir "$P663_ADD_DIR" --arg permsnotobject "$P663_PERMS_NOT_OBJECT" '
    def hex4: [(. / 4096 | floor) % 16, (. / 256 | floor) % 16, (. / 16 | floor) % 16, . % 16]
      | map("0123456789abcdef"[.:. + 1]) | add;
    def show: tojson | explode
      | map(if . < 127 then [.]
            elif . < 65536 then ("\\u" + hex4 | explode)
            else (. - 65536) as $v
              | ("\\u" + ((55296 + ($v / 1024 | floor)) | hex4)
                 + "\\u" + ((56320 + ($v % 1024)) | hex4) | explode)
            end)
      | add | implode
      | if length > 200 then .[0:200] + "...[truncated]" else . end;
    {
      enabledPlugins: "the shared settings enable no plugin",
      extraKnownMarketplaces: "the shared settings declare no marketplace",
      additionalMarketplaces: "Claude Code reads it as extraKnownMarketplaces, and the shared settings declare no marketplace",
      env: "a settings env block can load a plugin folder (CLAUDE_CODE_PLUGIN_DIRS) or change how plugins and marketplaces load"
    } as $why
    # DEFERRED: AB#865 - the per-file entry is looked up by the literal path the caller passes.
    | ($allow["*"] + ($allow[$file] // [])) as $ok
    | [inputs]
    | if length != 1 then error("not exactly one JSON document") else .[0] end
    | if type != "object" then error("top level is not an object") else . end
    | (keys_unsorted[] | select(IN($ok[]) | not)
       | "\(show) \($notallowed): \($why[.] // $generic)"),
      (if has("syncClaudeAiPlugins") | not then $syncabsent
       elif .syncClaudeAiPlugins != false then
         "syncClaudeAiPlugins is \(.syncClaudeAiPlugins | show), \($syncnotfalse)"
       else empty end),
      (if has("syncClaudeAiSkills") | not then $skillsabsent
       elif .syncClaudeAiSkills != false then
         "syncClaudeAiSkills is \(.syncClaudeAiSkills | show), \($skillsnotfalse)"
       else empty end),
      (if has("permissions") | not then empty
       elif (.permissions | type) != "object" then
         "permissions has type \(.permissions | type), \($permsnotobject)"
       elif .permissions | has("additionalDirectories") then $adddir
       else empty end)
  '
}

# p663_first_line / p663_last_line — the first line of stdin (jq's output), or
# its last non-blank line (jq's stderr: its own error comes last, after any
# warning), printable ASCII only, capped, so a tool or parser message quoted in
# a FAIL line cannot forge or disguise it.
p663_first_line() { sed -n 1p | LC_ALL=C tr -cd '[:print:]' | cut -c 1-200; }
p663_last_line() { sed '/^[[:space:]]*$/d' | tail -n 1 | LC_ALL=C tr -cd '[:print:]' | cut -c 1-200; }

p663_fail=0
# DEFERRED: AB#865 - no trap removes this temp file if the run is interrupted.
if ! p663_err="$(mktemp "${TMPDIR:-/tmp}/validate-config-p663-err.XXXXXX")"; then
  echo "FAIL: mktemp failed — no shared settings file was checked for plugins"
  p663_fail=1
else
  # The probe: one built-in fixture per branch the function judges, each paired
  # with the one line a working jq prints for it, built from the message
  # literals above. The first fixture's key carries a code point above DEL and
  # an astral one, so both escaping branches of `show` run on this jq. Each is
  # judged on stdout and exit status alone, by exact string comparison (not a
  # glob: a backslash in the expected text would be a glob escape); stderr is
  # quoted only on failure. The first fixture that fails stops the probe.
  p663_probe_name=(
    'a key off the allowlist'
    'syncClaudeAiPlugins absent'
    'syncClaudeAiPlugins not false'
    'permissions.additionalDirectories'
    'a permissions value that is not an object'
    'syncClaudeAiSkills absent'
    'syncClaudeAiSkills not false'
  )
  p663_probe_in=(
    '{"syncClaudeAiPlugins": false, "syncClaudeAiSkills": false, "hooks": {}, "z\u00e9\ud83d\ude00": 0}'
    '{"syncClaudeAiSkills": false, "hooks": {}}'
    '{"syncClaudeAiPlugins": true, "syncClaudeAiSkills": false}'
    '{"syncClaudeAiPlugins": false, "syncClaudeAiSkills": false, "permissions": {"additionalDirectories": []}}'
    '{"syncClaudeAiPlugins": false, "syncClaudeAiSkills": false, "permissions": []}'
    '{"syncClaudeAiPlugins": false, "hooks": {}}'
    '{"syncClaudeAiPlugins": false, "syncClaudeAiSkills": 0}'
  )
  p663_probe_want=(
    '"z\u00e9\ud83d\ude00" '"$P663_NOT_ALLOWED: $P663_GENERIC"
    "$P663_SYNC_ABSENT"
    "syncClaudeAiPlugins is true, $P663_SYNC_NOT_FALSE"
    "$P663_ADD_DIR"
    "permissions has type array, $P663_PERMS_NOT_OBJECT"
    "$P663_SKILLS_SYNC_ABSENT"
    "syncClaudeAiSkills is 0, $P663_SKILLS_SYNC_NOT_FALSE"
  )
  for p663_i in "${!p663_probe_in[@]}"; do
    p663_probe_rc=0
    p663_probe_got="$(printf '%s' "${p663_probe_in[$p663_i]}" \
      | plugin_settings_violations probe 2>"$p663_err")" || p663_probe_rc=$?
    if [ "$p663_probe_rc" -ne 0 ] || [ "$p663_probe_got" != "${p663_probe_want[$p663_i]}" ]; then
      if [ "$p663_probe_rc" -ne 0 ]; then
        p663_probe_said="$(p663_last_line <"$p663_err")"
      else
        p663_probe_said="$(p663_first_line <<<"$p663_probe_got")"
      fi
      echo "FAIL: jq could not judge the built-in plugin-settings fixture for ${p663_probe_name[$p663_i]} (exit $p663_probe_rc; got: $p663_probe_said) — a tool failure (jq missing, broken or incompatible), not a defect in the shared settings; no shared settings file was checked"
      p663_fail=1
      break
    fi
  done
  if [ "$p663_fail" -eq 0 ]; then
    for p663_file in home/settings.base.json settings.json settings.example.json; do
      if [ ! -f "$p663_file" ]; then
        echo "FAIL: $p663_file not found — cannot verify it carries only allowlisted keys"
        p663_fail=1
        continue
      fi
      # shellcheck disable=SC2094  # the argument only names the file's allowlist entry; nothing writes it
      if ! p663_hits="$(plugin_settings_violations "$p663_file" <"$p663_file" 2>"$p663_err")"; then
        echo "FAIL: $p663_file cannot be checked for plugins — it is unreadable or not exactly one JSON object ($(p663_last_line <"$p663_err"))"
        p663_fail=1
        continue
      fi
      if [ -z "$p663_hits" ]; then
        echo "ok:   $p663_file carries only allowlisted top-level keys, so no plugin, marketplace or env key, sets syncClaudeAiPlugins and syncClaudeAiSkills to false and adds no directory"
      else
        while IFS= read -r p663_hit; do
          echo "FAIL: $p663_file: $p663_hit"
        done <<<"$p663_hits"
        p663_fail=1
      fi
    done
  fi
  rm -f "$p663_err"
fi
[ "$p663_fail" -eq 0 ] || fail=1

echo "== Process profiles =="
PROCESS_PROFILE_REQUIRED_KEYS=(workItemTypes fields states readyTag)
# process_profile_missing_keys <file> — the SINGLE source of truth for "which
# required keys does this profile lack", used by BOTH profile blocks below
# AND their own negative control (the AB#535 lesson: a control that retypes
# its own 'jq -e ".$key"' loop can stay green after this one regresses).
# Prints the missing keys, space-separated; empty output means none missing.
process_profile_missing_keys() {
  local f="$1" key missing=()
  for key in "${PROCESS_PROFILE_REQUIRED_KEYS[@]}"; do
    jq -e ".$key" "$f" >/dev/null 2>&1 || missing+=("$key")
  done
  printf '%s' "${missing[*]}"
}

# Validate default profile
f="scripts/boards/default-process.json"
if [ -f "$f" ]; then
  if json_file_valid "$f"; then
    missing_keys_str="$(process_profile_missing_keys "$f")"
    if [ -z "$missing_keys_str" ]; then
      echo "ok:   $f"
    else
      echo "FAIL: $f missing keys: $missing_keys_str"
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
  if json_file_valid "$f"; then
    missing_keys_str="$(process_profile_missing_keys "$f")"
    if [ -z "$missing_keys_str" ]; then
      echo "ok:   $f"
    else
      echo "FAIL: $f missing keys: $missing_keys_str"
      fail=1
    fi
  else
    echo "FAIL: $f is not valid JSON"
    fail=1
  fi
fi

# Negative control: prove process_profile_missing_keys — the SAME function
# both profile blocks above call — actually fires on a profile missing a
# key, using an isolated mktemp file — never scripts/boards/default-process.json
# or board-process.json — so a concurrent validate-config.sh run can never
# observe it (the AB#544 lesson).
profile_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-profile-neg-fixture.XXXXXX")"
printf '{"workItemTypes":[],"fields":[],"states":[]}' >"$profile_neg_fixture"
profile_neg_missing="$(process_profile_missing_keys "$profile_neg_fixture")"
if [ -z "$profile_neg_missing" ]; then
  echo "FAIL: negative control — process_profile_missing_keys found nothing missing on a fixture deliberately lacking 'readyTag'; the process-profile key check above cannot be trusted"
  fail=1
else
  echo "ok:   negative control — process_profile_missing_keys reports '$profile_neg_missing' missing on an isolated mktemp fixture, confirming the process-profile check above has teeth"
fi
rm -f "$profile_neg_fixture"

echo "== Agent frontmatter =="
# has_frontmatter_fence <file> — the SINGLE source of truth for "does this
# file open with a '---' frontmatter fence", used by both the real loop
# below AND its own negative control (the AB#535 lesson: a control that
# retypes its own 'head -n1 == ---' can stay green after this one
# regresses).
has_frontmatter_fence() { [ "$(head -n1 "$1")" = "---" ]; }

while IFS= read -r -d '' f; do
  ferr=0
  if ! has_frontmatter_fence "$f"; then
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

# Negative control: prove has_frontmatter_fence — the SAME function the
# loop above calls — actually fires, using an isolated mktemp file — never
# home/agents/ — so a concurrent validate-config.sh run can never observe
# it (the AB#544 lesson).
agent_fm_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-agent-fm-neg-fixture.XXXXXX")"
printf 'no frontmatter fence here\n' >"$agent_fm_neg_fixture"
if has_frontmatter_fence "$agent_fm_neg_fixture"; then
  echo "FAIL: negative control — has_frontmatter_fence accepted a fixture with no opening fence; the agent-frontmatter fence check above cannot be trusted"
  fail=1
else
  echo "ok:   negative control — has_frontmatter_fence rejects a fixture with no opening fence, confirming the agent-frontmatter fence check above has teeth"
fi
rm -f "$agent_fm_neg_fixture"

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
# portable_issue_ref_hits <file> — the SINGLE source of truth for "does this
# file cite a bare project-specific issue ref outside a fenced code block",
# used by both the real loop below AND its own negative control (the AB#535
# lesson: a control that retypes its own copy of this awk program can stay
# green after this one regresses).
portable_issue_ref_hits() {
  awk 'BEGIN{fence=0} /^[[:space:]]*```/{fence=!fence; next} !fence && /(^|[^A-Za-z0-9_\/])#[0-9]{2,}/{print NR": "$0}' "$1"
}

refs=0
while IFS= read -r -d '' f; do
  hits="$(portable_issue_ref_hits "$f")"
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

# Negative control: prove portable_issue_ref_hits — the SAME function the
# loop above calls — actually fires on a bare issue ref, using an isolated
# mktemp file — never under home/ or templates/ — so a concurrent
# validate-config.sh run scanning those real trees can never observe it
# (the AB#544 lesson).
issue_ref_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-issue-ref-neg-fixture.XXXXXX")"
printf 'see #1234 for details\n' >"$issue_ref_neg_fixture"
issue_ref_neg_hits="$(portable_issue_ref_hits "$issue_ref_neg_fixture")"
if [ -n "$issue_ref_neg_hits" ]; then
  echo "ok:   negative control — portable_issue_ref_hits catches a bare '#1234' fixture, confirming the issue-ref scan above has teeth"
else
  echo "FAIL: negative control — portable_issue_ref_hits did not catch a bare '#1234' fixture; the issue-ref scan above cannot be trusted"
  fail=1
fi
rm -f "$issue_ref_neg_fixture"

# These agents install into every project — a Java backend and a React frontend get
# the same files a Flutter app does. An agent that assumes one stack ("run
# `flutter test`", "the Firestore rules") is wrong everywhere else, and wrong in a
# way that reads as authoritative. Keep the LESSON, drop the stack: say "the
# project's data-access rules", "boot the service container", "the release
# channel's secret-injection mechanism". A line that deliberately lists several
# stacks as examples can opt out with a trailing <!-- stack-list --> marker.
echo "== Portable config: no single-stack assumptions =="
# portable_single_stack_hits <file> — the SINGLE source of truth for "does
# this file assume one stack", used by both the real loop below AND its own
# negative control (the AB#535 lesson: a control that retypes its own copy
# of this pattern can stay green after this one regresses).
portable_single_stack_hits() {
  grep -niE 'turrar|pokerslice|firestore|firebase|pubspec|riverpod|cocoapods|xcode|gradle|flutter|dart-define|\bAVD\b' "$1" | grep -v 'stack-list' || true
}

stack=0
while IFS= read -r -d '' f; do
  hits="$(portable_single_stack_hits "$f")"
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

# Negative control: prove portable_single_stack_hits — the SAME function the
# loop above calls — actually fires, using an isolated mktemp file — never
# under home/ or templates/ — so a concurrent validate-config.sh run
# scanning those real trees can never observe it (the AB#544 lesson).
stack_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-stack-neg-fixture.XXXXXX")"
printf 'run flutter test to verify\n' >"$stack_neg_fixture"
if [ -n "$(portable_single_stack_hits "$stack_neg_fixture")" ]; then
  echo "ok:   negative control — portable_single_stack_hits catches a 'flutter'-shaped fixture, confirming the single-stack scan above has teeth"
else
  echo "FAIL: negative control — portable_single_stack_hits did not catch a 'flutter'-shaped fixture; the single-stack scan above cannot be trusted"
  fail=1
fi
rm -f "$stack_neg_fixture"

# The hand-written README agent tree was reconciled with disk by this script
# until the generated component inventory below took over: that inventory covers
# agents, hooks AND skills, is regenerated rather than hand-kept, and fails the
# same way on drift. Two hand-maintained inventories of the same thing is one
# too many, so the tree no longer lists individual agents — and this check must
# not come back, or the ASCII art becomes a second source of truth again.
echo "== README agent tree (superseded by the generated inventory) =="
# readme_tree_lists_agents <file> — the SINGLE source of truth for "does the
# README structure tree list individual agent files", used by both the real
# check below AND its own negative control (the AB#535 lesson: a control
# that retypes its own copy of this sed/grep pipeline can stay green after
# this one regresses).
readme_tree_lists_agents() {
  sed -n '/^│   ├── agents\//,/^│   ├── hooks\//p' "$1" | grep -qE '[a-z-]+\.md'
}

if readme_tree_lists_agents README.md; then
  echo "FAIL: the README structure tree lists individual agent files again."
  echo "      Agents are enumerated by the generated component inventory; keep the tree structural."
  fail=1
else
  echo "ok:   README structure tree stays structural; agents come from the generated inventory"
fi

# Negative control: prove readme_tree_lists_agents — the SAME function the
# check above calls — actually fires on a structure tree that lists an
# individual agent file again, fed via an isolated mktemp file — never
# README.md itself — so this cannot race a concurrent validate-config.sh
# run reading the real README (the AB#544 lesson).
readme_tree_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-readme-tree-neg-fixture.XXXXXX")"
printf '│   ├── agents/\n│   │   └── reviewer.md\n│   ├── hooks/\n' >"$readme_tree_neg_fixture"
if readme_tree_lists_agents "$readme_tree_neg_fixture"; then
  echo "ok:   negative control — readme_tree_lists_agents catches a fixture tree listing an individual agent file, confirming the README-tree scan above has teeth"
else
  echo "FAIL: negative control — readme_tree_lists_agents did not catch a fixture tree listing an individual agent file; the README-tree scan above cannot be trusted"
  fail=1
fi
rm -f "$readme_tree_neg_fixture"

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
    tmp_block="$(mktemp "${TMPDIR:-/tmp}/validate-config-tmp-block.XXXXXX")"
    tmp_readme="$(mktemp "${TMPDIR:-/tmp}/validate-config-tmp-readme.XXXXXX")"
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
# the caller reports a dispatch, nothing runs, and the failure looks like a
# silent no-op rather than a missing file. Every table that names agents is
# checked: every skill's references/dispatch.md classification table. (The
# per-agent specialization table in the shared consumption contract
# home/skills/drain/references/handoff.md is documentation, not a routing
# source, so it is not read here.)
#
# Skill dispatch tables are discovered rather than listed: a skill that adds its
# own routing table must be covered the day it lands, not the day someone
# remembers to add it here. Only the leading '| Classification | Agent(s) |'
# table in each file is read, and only up to its first non-table line — so a
# migration-mapping table naming FUTURE agents (which by definition are not yet
# on disk) sits below it without failing this check.
#
# Emptiness is checked PER FILE, not on the union. A header renamed to
# '| Classification | Agents |' still leaves the other files' names in the union,
# so a union-only check reports success while silently validating nothing in the
# file that drifted — the check would decay exactly like the prose it replaced.
# An extractor that finds no table in a file it was pointed at has drifted, and
# that is a failure in itself.
echo "== Dispatch tables route only to agents that exist =="
dispatch_tmp="$(mktemp "${TMPDIR:-/tmp}/validate-config-dispatch-tmp.XXXXXX")"
dispatch_drift=0

# The two table shapes, as separate literal awk programs: passing these regexes
# through `awk -v` would make them dynamic regexes, where the backslash escapes
# are consumed at string-assignment time and the match silently stops working.
_extract_classification_table() {
  awk -F'|' '/^\| *Classification *\| *Agent\(s\) *\|/ {f=1; next}
             f && /^\|/ {print $3}
             f && !/^\|/ {exit}' "$1"
}

# _record_dispatch <file> <raw-column-text>
_record_dispatch() {
  local label="$1" raw="$2" names
  names="$(printf '%s\n' "$raw" | tr ',' '\n' | tr -d ' `' | grep -vE '^-*$' | grep -v '^$')"
  if [ -z "$names" ]; then
    echo "FAIL: $label has no parsable dispatch table — its header has drifted from"
    echo "      what this check extracts, so nothing in it is being validated"
    dispatch_drift=1
    return
  fi
  printf '%s\n' "$names" >>"$dispatch_tmp"
}

while IFS= read -r -d '' dispatch_md; do
  _record_dispatch "$dispatch_md" "$(_extract_classification_table "$dispatch_md")"
done < <(find home/skills -name 'dispatch.md' -print0 2>/dev/null)

dispatch_names="$(LC_ALL=C sort -u "$dispatch_tmp")"
rm -f "$dispatch_tmp"
[ "$dispatch_drift" -eq 0 ] || fail=1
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

# scripts/git-hooks/pre-commit is a REAL git hook (wired via `core.hooksPath`
# by install.sh), not one of the home/hooks/ Claude Code PreToolUse hooks
# above, so it's deliberately outside that loop's wiring-count check — but its
# executable bit is exactly as load-bearing: git silently does not run a
# hook file that isn't executable, so a commit-time `chmod -x` (or a checkout
# that drops the bit) makes the secret-scan backstop inert with no error from
# git at all. This is also, plainly: tracked tree code that runs automatically
# on every commit git makes in this repo once install.sh has wired it up —
# see docs/security.md § Config integrity for that property stated for a reviewer, not
# just asserted here for CI. The same goes for the two hooks that keep main to
# what the server has (pre-push, reference-transaction). The section keeps its
# name: docs/security-claims.manifest and the falsification manifest cite it.
echo "== git pre-commit hook is executable =="
# is_executable_file <path> — the SINGLE source of truth for the executable
# check this gate runs, used by both the real check below AND its own
# negative control (the AB#535 lesson: a control that retypes its own
# '[ -x ... ]' can stay green after this one regresses).
is_executable_file() { [ -x "$1" ]; }

# The three names must exist; every other file there must be executable too.
for _git_hook in $(printf '%s\n' pre-commit pre-push reference-transaction scripts/git-hooks/* | sed 's|.*/||' | sort -u); do
  if is_executable_file "scripts/git-hooks/$_git_hook"; then
    echo "ok:   scripts/git-hooks/$_git_hook is executable"
  else
    echo "FAIL: scripts/git-hooks/$_git_hook is missing or not executable — git silently runs nothing in its place"
    fail=1
  fi
done

# Negative control: prove is_executable_file — the SAME function the check
# above calls — actually fires, using an isolated mktemp file — never
# scripts/git-hooks/pre-commit — so a concurrent validate-config.sh run can
# never observe it (the AB#544 lesson).
precommit_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-precommit-neg-fixture.XXXXXX")"
chmod -x "$precommit_neg_fixture"
if is_executable_file "$precommit_neg_fixture"; then
  echo "FAIL: negative control — is_executable_file reported a chmod -x fixture as executable; the pre-commit executable check above cannot be trusted"
  fail=1
else
  echo "ok:   negative control — is_executable_file catches a non-executable mktemp fixture, confirming the pre-commit executable check above has teeth"
fi
rm -f "$precommit_neg_fixture"

# Every hook the shipped settings wire up must exist and be executable, and every
# hook that exists should be wired up — an unreferenced hook is a mechanism
# nobody is running.
echo "== Shipped hooks are wired into home/settings.base.json =="
# hooks_wired_from_settings <settings-file> / hooks_on_disk <hooks-dir> — the
# SINGLE source of truth for the two sets this gate compares, used by both
# the real check below AND its own negative control (the AB#535 lesson: a
# control that retypes its own jq/find pipeline — or worse, fabricates the
# two sets in memory without exercising either pipeline at all — can stay
# green after these regress).
hooks_wired_from_settings() {
  jq -r '[.hooks[]?[]?.hooks[]?.command] | .[]' "$1" 2>/dev/null \
    | sed 's#.*/##' | LC_ALL=C sort -u
}
hooks_on_disk() {
  # lib.sh and jq-neutral.sh (AB#1054) are libraries the hooks source, not hooks
  find "$1" -name '*.sh' -exec basename {} \; | grep -v -e '^lib.sh$' -e '^jq-neutral.sh$' | LC_ALL=C sort -u
}

wired="$(hooks_wired_from_settings home/settings.base.json)"
on_disk="$(hooks_on_disk home/hooks)"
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

# Negative control: prove hooks_wired_from_settings / hooks_on_disk — the
# SAME functions the check above calls — actually fire on a mismatch, using
# an isolated mktemp settings.json and hooks dir fixture (a real jq parse
# and a real find/basename walk, not an in-memory fabrication of their
# output) — never home/settings.base.json or home/hooks/ — so a concurrent
# validate-config.sh run can never observe these fixtures (the AB#544
# lesson).
wire_neg_dir="$(mktemp -d "${TMPDIR:-/tmp}/validate-config-wire-neg-dir.XXXXXX")"
mkdir -p "$wire_neg_dir/hooks"
printf '#!/usr/bin/env bash\n' >"$wire_neg_dir/hooks/a.sh"
printf '#!/usr/bin/env bash\n' >"$wire_neg_dir/hooks/c.sh"
cat >"$wire_neg_dir/settings.json" <<'WIREFIXTURE'
{"hooks":{"PreToolUse":[{"hooks":[{"command":"$HOME/.claude/hooks/a.sh"},{"command":"$HOME/.claude/hooks/b.sh"}]}]}}
WIREFIXTURE
wire_neg_wired="$(hooks_wired_from_settings "$wire_neg_dir/settings.json")"
wire_neg_on_disk="$(hooks_on_disk "$wire_neg_dir/hooks")"
if [ "$wire_neg_wired" = "$wire_neg_on_disk" ]; then
  echo "FAIL: negative control — hooks_wired_from_settings/hooks_on_disk reported a deliberately mismatched fixture pair as equal; the hooks-wired check above cannot be trusted"
  fail=1
else
  wire_neg_hit="$(comm -23 <(printf '%s\n' "$wire_neg_on_disk") <(printf '%s\n' "$wire_neg_wired"))"
  if [ -n "$wire_neg_hit" ]; then
    echo "ok:   negative control — hooks_wired_from_settings/hooks_on_disk disagree on a fixture pair with an unwired hook on disk, confirming the hooks-wired check above has teeth"
  else
    echo "FAIL: negative control — comm did not report the deliberately unwired fixture hook; the hooks-wired check above cannot be trusted"
    fail=1
  fi
fi
rm -rf "$wire_neg_dir"

# AB#535: the basename-only check above cannot see WHICH directory a hook
# command resolves through — it stripped the directory to compare. That is
# exactly how "$CLAUDE_CONFIG_DIR/hooks/foo.sh" shipped for months looking
# wired: CLAUDE_CONFIG_DIR is unset in the real hook execution environment, so
# every wired command actually expanded to "/hooks/foo.sh" -> exit 127 ->
# Claude Code treats a non-2 exit as non-blocking -> every governance hook
# failed OPEN, silently, with zero entries in gate-log.jsonl to show it.
#
# The fix is not "check the command resolves on disk right now" — at
# repo-validation time (including in CI's throwaway HOME) ~/.claude may not
# exist yet, so any resolution-based probe would itself have to assume an
# environment. Instead this is a STATIC contract: a hook command is only
# provably resolvable in the real hook env if it is spelled with a prefix that
# is guaranteed set there. $HOME is that prefix (install.sh symlinks
# ~/.claude/hooks -> home/hooks); $CLAUDE_CONFIG_DIR is not guaranteed set and
# is therefore FORBIDDEN in any hook command, full stop. Do not add it back —
# that is precisely the AB#535 regression.
echo "== Hook commands resolve in the real hook env (AB#535: \$CLAUDE_CONFIG_DIR is unset there) =="
# shellcheck disable=SC2016  # single-quoted on purpose: this is a literal prefix to match, not an expansion
REQUIRED_HOOK_CMD_PREFIX='$HOME/.claude/hooks/'

# classify_hook_cmd is the SINGLE source of truth for "is this hook command
# provably resolvable in the real hook env", used by BOTH the real check below
# AND its negative controls. A negative control that re-implements the case
# pattern inline instead of calling the real function can stay green after the
# real function's forbidden-var arm is deleted — that shape shipped once
# already (AB#535) and is exactly what a shared function forecloses: deleting
# the arm here breaks the control too, because there is only one arm to delete.
#
# Return codes:
#   0  ok — $HOME/.claude/hooks/-prefixed, a plain .sh basename, file exists
#   1  forbidden — contains the literal string $CLAUDE_CONFIG_DIR
#   2  unprefixed — does not start with $HOME/.claude/hooks/ at all
#   3  bad name — prefixed, but the remainder is empty, has a path separator or
#      other non-plain-filename character, contains "..", or isn't a .sh file
#      (AB#535 follow-up: "$HOME/.claude/hooks/../../tools/x.sh" passed the
#      prefix+existence checks that shipped first — the remainder must be
#      constrained to a plain filename, not just checked for existence)
#   4  missing — prefixed, a well-formed plain .sh basename, but no matching
#      file under home/hooks/
classify_hook_cmd() {
  local cmd="$1" base_name
  # shellcheck disable=SC2016  # literal string match below, not an expansion
  case "$cmd" in
    *'$CLAUDE_CONFIG_DIR'*) return 1 ;;
    "${REQUIRED_HOOK_CMD_PREFIX}"*)
      base_name="${cmd#"$REQUIRED_HOOK_CMD_PREFIX"}"
      case "$base_name" in
        # empty, contains anything other than a plain filename character, or
        # contains ".." anywhere (belt-and-suspenders with the character class,
        # which already rejects "/" and so already blocks traversal — kept
        # explicit because "no shell metacharacters" alone is not "no ..").
        ''|*[!A-Za-z0-9._-]*|*..*) return 3 ;;
        *.sh)
          if [ -f "home/hooks/$base_name" ]; then
            return 0
          else
            return 4
          fi
          ;;
        *) return 3 ;;
      esac
      ;;
    *) return 2 ;;
  esac
}

resolv_err=0
resolv_checked=0
# AB#535 follow-up: the example settings ship a hook command too and had zero
# coverage from this gate — a drift there is invisible until someone actually
# runs the example. Check every settings file that wires hook commands, not
# just the shipped base.
for settings_file in home/settings.base.json settings.json settings.example.json; do
  if [ ! -f "$settings_file" ]; then
    echo "FAIL: $settings_file not found — cannot verify hook command resolvability"
    fail=1
    continue
  fi
  hook_cmds="$(jq -r '[.hooks[]?[]?.hooks[]?.command] | .[]' "$settings_file" 2>/dev/null)"
  if [ -z "$hook_cmds" ]; then
    echo "FAIL: could not enumerate any hook command from $settings_file — cannot verify resolvability"
    fail=1
    continue
  fi
  while IFS= read -r cmd; do
    [ -n "$cmd" ] || continue
    resolv_checked=$((resolv_checked + 1))
    classify_hook_cmd "$cmd"
    case "$?" in
      0)
        echo "ok:   $settings_file: $cmd resolves under \$HOME/.claude/hooks/"
        ;;
      1)
        echo "FAIL: $settings_file: hook command '$cmd' uses \$CLAUDE_CONFIG_DIR, which is unset in the real hook"
        echo "      execution environment (AB#535) — it would expand to '/hooks/...', exit 127,"
        echo "      and Claude Code would treat that as non-blocking. Use \$HOME/.claude/hooks/ instead."
        resolv_err=1
        ;;
      2)
        echo "FAIL: $settings_file: hook command '$cmd' does not start with '${REQUIRED_HOOK_CMD_PREFIX}' — its"
        echo "      resolvability in the real hook env cannot be proven statically"
        resolv_err=1
        ;;
      3)
        # shellcheck disable=SC2016  # literal $HOME/.../NAME.sh below, not an expansion
        printf 'FAIL: %s: hook command '"'"'%s'"'"' does not resolve to a plain $HOME/.claude/hooks/NAME.sh\n' \
          "$settings_file" "$cmd"
        echo "      filename (no path separators, no '..', must end in .sh) — its resolvability"
        echo "      in the real hook env cannot be proven statically"
        resolv_err=1
        ;;
      4)
        echo "FAIL: $settings_file: $cmd has no matching home/hooks/${cmd#"$REQUIRED_HOOK_CMD_PREFIX"} on disk"
        resolv_err=1
        ;;
    esac
  done <<<"$hook_cmds"
done
if [ "$resolv_checked" -eq 0 ]; then
  echo "FAIL: enumerated zero hook commands to check — the resolvability gate ran nothing"
  fail=1
elif [ "$resolv_err" -eq 0 ]; then
  echo "ok:   every wired hook command (base, root and example settings) resolves under a prefix guaranteed set in the hook env"
else
  fail=1
fi

# Negative controls: prove classify_hook_cmd actually catches the AB#535 shape
# (a $CLAUDE_CONFIG_DIR command) and the traversal follow-up (a well-prefixed
# command whose remainder escapes home/hooks/ via "..") rather than passing
# vacuously. A check with no failing fixture is unverified — the original
# basename-only check "passed" for months with the live bug in place, and the
# first fix's prefix+existence check "passed" a traversal payload end to end.
# Also assert a real good command classifies as ok (0) — a control that only
# ever tests failure cases cannot tell "detects evil" from "rejects everything".
# shellcheck disable=SC2016  # literal prefix, not an expansion
if classify_hook_cmd '$CLAUDE_CONFIG_DIR/hooks/evil.sh'; then
  echo "FAIL: negative control did not fire — the \$CLAUDE_CONFIG_DIR detection in classify_hook_cmd has regressed"
  fail=1
elif [ "$?" -eq 1 ]; then
  echo "ok:   negative control — a synthetic \$CLAUDE_CONFIG_DIR hook entry is caught by classify_hook_cmd (1)"
else
  echo "FAIL: negative control fired with the wrong code — the \$CLAUDE_CONFIG_DIR detection in classify_hook_cmd has regressed"
  fail=1
fi

# shellcheck disable=SC2016  # literal prefix, not an expansion
if classify_hook_cmd '$HOME/.claude/hooks/../../tools/x.sh'; then
  echo "FAIL: negative control did not fire — classify_hook_cmd accepted a directory-traversal hook command"
  fail=1
else
  echo "ok:   negative control — a \$HOME/.claude/hooks/ traversal payload is rejected by classify_hook_cmd"
fi

# shellcheck disable=SC2016  # literal prefix, not an expansion
if classify_hook_cmd '$HOME/.claude/hooks/session-context.sh'; then
  echo "ok:   positive control — a real, well-formed hook command classifies as ok (0)"
else
  echo "FAIL: positive control failed — classify_hook_cmd rejected a known-good hook command"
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

# A protected-path list that does not protect ITSELF is advisory. One ungated
# commit setting {"protected":[]} disarms every other entry, and — because the
# drain's security-reviewer trigger also reads a gate.json — that same commit
# can report "nothing protected" about the very diff that disarmed the gate.
# Verified: a branch emptying gate.json and editing a hook got zero gating, zero
# logging, and protected_touched=0 on its own diff. Self-protection is safe:
# gate-tracked-edit.sh exempts the wi-context marker BEFORE it tests the globs,
# so a project can always still acquire the context that lets it edit its gate.
#
# The test is "does any declared glob MATCH the file", not "is the literal
# string present": '.claude/gate.json', '.claude/*' and '.claude/**' all protect
# it, and failing the broader ones would push a repo to NARROW its config to
# satisfy this linter — a check that rewards weakening is worse than no check.
# The gate's own matcher decides, so this check and the hook can never disagree
# about what a glob covers. Note the array-with-count-guard form: an unquoted
# expansion here would be pathname-expanded by the shell before the matcher saw
# it, which is exactly the bug this pattern exists to avoid.
if [ -f .claude/gate.json ]; then
  gate_globs=()
  while IFS= read -r g; do
    [ -n "$g" ] && gate_globs+=("$g")
  done < <(jq -r '.protected[]? | select(type == "string")' .claude/gate.json 2>/dev/null)

  if [ -f home/hooks/lib.sh ]; then
    # shellcheck source=/dev/null
    . home/hooks/lib.sh
  fi

  if ! declare -F hook_path_matches >/dev/null 2>&1; then
    echo "FAIL: home/hooks/lib.sh did not provide hook_path_matches — cannot judge gate self-protection"
    fail=1
  elif [ "${#gate_globs[@]}" -gt 0 ] \
       && hook_path_matches ".claude/gate.json" "${gate_globs[@]}"; then
    echo "ok:   .claude/gate.json protects itself"
  else
    echo "FAIL: .claude/gate.json declares no pattern covering '.claude/gate.json' —"
    echo "      an ungated commit could empty it and silently disarm every other entry."
    echo "      Add '.claude/gate.json' (or a broader '.claude/**') to 'protected'."
    fail=1
  fi
fi

# verify_allowlist is OPTIONAL (absent = no headless drain may run a verify
# command here, which is the safe default). But a malformed one is worse than a
# missing one: /drain's headless check reads it with `.verify_allowlist[]? |
# select(type=="string")`, so a string-instead-of-array or a list with a
# non-string entry silently yields FEWER allowed prefixes — never an error. The
# allowlist would appear to be in force while authorizing nothing, or worse,
# appear absent and block every item.
if [ -f .claude/gate.json ] && jq -e 'has("verify_allowlist")' .claude/gate.json >/dev/null 2>&1; then
  if jq -e '(.verify_allowlist | type == "array") and (.verify_allowlist | length > 0)
            and (.verify_allowlist | map(type == "string" and length > 0) | all)' \
       .claude/gate.json >/dev/null 2>&1; then
    echo "ok:   .claude/gate.json declares $(jq '.verify_allowlist | length' .claude/gate.json) verify_allowlist prefixes"
  else
    echo "FAIL: .claude/gate.json 'verify_allowlist' must be a non-empty array of non-empty strings"
    fail=1
  fi
fi

# REQ-644. A repo's governance posture is DECLARED (gate.json's `governance`
# key, plus optional per-dial overrides) and RESOLVED by
# scripts/governance-profile.sh. Two things can rot here, and both are silent:
#
#   1. The shipped template stops carrying a profile. Every freshly onboarded
#      repo then starts with no declaration at all — which the resolver treats
#      as the most-governed profile *and warns about*, so nothing breaks
#      loudly; it just means every new project permanently runs on a warning
#      instead of a decision. The template is the one file that MUST declare.
#   2. A declaration drifts out of the resolver's vocabulary — a profile or a
#      dial value that no longer exists. That is a hard error at resolve time,
#      i.e. discovered by whoever next asks for the posture, which is exactly
#      when you least want to find out.
#
# Both checks run THROUGH the resolver (`--validate`), never against a second
# copy of the value lists kept here. A retyped enumeration in the linter is the
# AB#535 shape: it stays green after the original changes, so the gate reports
# on a vocabulary nothing uses any more. The same reasoning applies to the dial
# table in docs/governance-profile.md, which is a GENERATED block compared
# against `--print-table` rather than prose anyone has to remember to update.
echo "== Governance profile (gate.json) =="
GOVERNANCE_RESOLVER="scripts/governance-profile.sh"
GOVERNANCE_DOC="docs/governance-profile.md"
if [ ! -f "$GOVERNANCE_RESOLVER" ]; then
  echo "FAIL: $GOVERNANCE_RESOLVER not found — no repo's governance posture can be resolved, and every gate.json declaration here is unchecked"
  fail=1
else
  # governance_declaration_valid <gate-file> — the SINGLE source of truth for
  # "is this declaration well-formed", used by every arm below. It delegates to
  # the resolver; there is deliberately no logic here to drift.
  governance_declaration_valid() {
    bash "$GOVERNANCE_RESOLVER" --validate --require-governance --gate-file "$1" 2>&1
  }

  # The resolve call's EXIT STATUS and its output are both checked. The first
  # cut of this arm captured the JSON and read `.profile` out of it without
  # testing either, which made the whole section a rubber stamp: a resolver
  # replaced by `exit 0` with empty stdout printed two cheerful `ok:` lines
  # naming an empty profile at an empty rung. A gate that delegates its
  # judgement has to verify the delegate actually answered.
  for gov_file in templates/gate.json.example .claude/gate.json; do
    if [ ! -f "$gov_file" ]; then
      echo "FAIL: $gov_file not found — it must declare a governance profile"
      fail=1
    elif gov_out="$(governance_declaration_valid "$gov_file")"; then
      gov_rc=0
      gov_json="$(bash "$GOVERNANCE_RESOLVER" --gate-file "$gov_file" 2>&1)" || gov_rc=$?
      gov_profile="$(jq -r '.profile // empty' <<<"$gov_json" 2>/dev/null)"
      gov_rung="$(jq -r '.rung // empty' <<<"$gov_json" 2>/dev/null)"
      if [ "$gov_rc" -ne 0 ] || [ -z "$gov_profile" ] || [ -z "$gov_rung" ]; then
        echo "FAIL: $gov_file: $GOVERNANCE_RESOLVER returned no resolved posture (exit $gov_rc, profile='$gov_profile', rung='$gov_rung')."
        echo "      This section delegates its judgement to the resolver, so a resolver that answers nothing must fail the build, never pass it."
        printf '%s\n' "$gov_json" | sed 's/^/      /'
        fail=1
      else
        echo "ok:   $gov_file declares governance profile '$gov_profile' (rung $gov_rung) and every dial override it sets is one the resolver accepts"
        # This repository IS the harness: its own comment in .claude/gate.json
        # says it runs every dial at its most-governed value, and an unenforced
        # claim about a posture is the exact decay this whole mechanism exists
        # to stop. Pin the rung rather than trusting the comment.
        #
        # The RUNG ALONE IS NOT ENOUGH. It names the declared profile, and a
        # per-dial override sits underneath it: `{"governance":"regulated",
        # "dials":{"containment":"none","batch_approval":"auto-allowed",
        # "runtime_currency":"advisory"}}` still resolves to R3 while running
        # nothing like R3. Each of those overrides is, by construction, a
        # DEVIATION — so requiring the deviation list to be empty is what turns
        # "declares the top rung" into "actually runs at the top rung", and it
        # does so without this linter re-listing a single dial value.
        if [ "$gov_file" = ".claude/gate.json" ]; then
          if [ "$gov_rung" != "R3" ]; then
            echo "FAIL: .claude/gate.json resolves to rung $gov_rung ('$gov_profile') — this repository is the harness itself and must run at the most-governed rung (R3, 'regulated'). See docs/governance-profile.md."
            fail=1
          fi
          if ! jq -e '.deviations | length == 0' <<<"$gov_json" >/dev/null 2>&1; then
            echo "FAIL: .claude/gate.json declares rung $gov_rung but overrides dial(s) [$(jq -r '.deviations | join(", ")' <<<"$gov_json")] BELOW it —"
            echo "      the harness cannot claim the most-governed posture one dial at a time. Remove the override, or stop claiming the rung."
            fail=1
          fi
        fi
      fi
    else
      echo "FAIL: $gov_file carries an invalid governance declaration:"
      printf '%s\n' "$gov_out" | sed 's/^/      /'
      fail=1
    fi
  done

  if [ ! -f "$GOVERNANCE_DOC" ]; then
    echo "FAIL: $GOVERNANCE_DOC not found — the dial table has no documented home"
    fail=1
  elif ! grep -qx '<!-- dial-table:begin -->' "$GOVERNANCE_DOC" \
       || ! grep -qx '<!-- dial-table:end -->' "$GOVERNANCE_DOC"; then
    echo "FAIL: $GOVERNANCE_DOC is missing the <!-- dial-table:begin --> / <!-- dial-table:end --> markers"
    fail=1
  else
    gov_doc_block="$(awk '/^<!-- dial-table:begin -->$/{f=1} f{print} /^<!-- dial-table:end -->$/{if (f) exit}' "$GOVERNANCE_DOC")"
    gov_doc_expected="$(printf '<!-- dial-table:begin -->\n%s\n<!-- dial-table:end -->' \
      "$(bash "$GOVERNANCE_RESOLVER" --print-table)")"
    if [ "$gov_doc_block" = "$gov_doc_expected" ]; then
      echo "ok:   $GOVERNANCE_DOC's dial table matches the resolver's authoritative table"
    else
      echo "FAIL: $GOVERNANCE_DOC's dial table has drifted from the resolver's authoritative table:"
      diff <(printf '%s\n' "$gov_doc_block") <(printf '%s\n' "$gov_doc_expected") \
        | sed 's/^/      /'
      echo "      regenerate the block between the markers with: bash $GOVERNANCE_RESOLVER --print-table"
      fail=1
    fi
  fi
fi

# REQ-1034 (AB#1042): onboarding records the rung the Operator chose — which
# rung, who chose it, when — in the target repository's .claude/onboarding.json
# (schema onboarding/v1), and scripts/onboard/record.sh is its one writer. A
# later onboarding reads the recorded rung to decide whether a new choice would
# LOWER it, so a record that parses differently from how it reads (a repeated
# key, an unknown key, a rung outside the vocabulary) is a silent downgrade
# route, exactly as it was for gate.json (AB#646).
# The shape is judged by `record.sh validate` itself — never by a second copy
# of its rules here (the AB#535 lesson). Built-in fixtures run through it first,
# ALL IN ONE RUN (one resolver call, not one per fixture): each malformed one
# must be named on stderr and each valid one must not, and the run must exit 1.
# One misjudged fixture is one FAIL, and this repository's own record is then
# not judged. Whether the template protects the record is judged by
# `record.sh protects`, which asks the edit gate itself (gate-tracked-edit.sh,
# on a would-be write of the record in a scratch repository) — the same
# question set-rung asks before it writes — so this section needs no copy of
# the gate's matcher.
# THIS SECTION FAILS ON:
#   - scripts/onboard/record.sh missing;
#   - a built-in fixture misjudged, or the validate run not exiting 1;
#   - this repository's own .claude/onboarding.json, when present, refused;
#   - templates/gate.json.example not protecting .claude/onboarding.json (a
#     record onboarding writes but does not protect could be rewritten without
#     a work item).
echo "== Onboarding record is well-formed (.claude/onboarding.json, REQ-1034) =="
obr_script="scripts/onboard/record.sh"
obr_fail=0
if [ ! -f "$obr_script" ]; then
  echo "FAIL: $obr_script not found — onboarding has no writer for the rung record, and no record can be judged"
  obr_fail=1
elif ! obr_tmp="$(mktemp -d "${TMPDIR:-/tmp}/vc-onboarding-record.XXXXXX")"; then
  echo "FAIL: mktemp failed — the onboarding record was not checked"
  obr_fail=1
else
  # <name>|<file body, or @symlink: a symlink to a valid record>|<want: refuse or accept>
  obr_controls=(
    'a chosen rung|{"schema":"onboarding/v1","harness_release":"v1.2.3","governance":{"rung":"adopting","chosen_by":"A. Operator","chosen_at":"2026-01-02T03:04:05Z"},"legacy":[]}|accept'
    'an ungated choice|{"schema":"onboarding/v1","harness_release":"v1.2.3-4-gabc","governance":{"rung":"ungated","chosen_by":"A. Operator","chosen_at":"2026-01-02T03:04:05Z"},"legacy":[]}|accept'
    'an undecided record|{"schema":"onboarding/v1","harness_release":"unknown","legacy":[]}|accept'
    'a leap day|{"schema":"onboarding/v1","harness_release":"v1","governance":{"rung":"regulated","chosen_by":"A. Operator","chosen_at":"2024-02-29T23:59:59Z"},"legacy":[]}|accept'
    'an empty file||refuse'
    'a symlinked record|@symlink|refuse'
    'two top-level values|{"schema":"onboarding/v1","harness_release":"v1","legacy":[]} {}|refuse'
    'a top-level array|[]|refuse'
    'a repeated governance key|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"regulated","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z"},"governance":{"rung":"ungated","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'a repeated rung key|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"regulated","rung":"ungated","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'an unknown key|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"posture":"x"}|refuse'
    'a wrong schema|{"schema":"onboarding/v0","harness_release":"v1","legacy":[]}|refuse'
    'no harness release|{"schema":"onboarding/v1","legacy":[]}|refuse'
    'a harness release with a trailing newline|{"schema":"onboarding/v1","harness_release":"v1\n","legacy":[]}|refuse'
    'legacy not an array|{"schema":"onboarding/v1","harness_release":"v1","legacy":{}}|refuse'
    'a rung outside the vocabulary|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"lax","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'no chooser|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'a chooser with a newline|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a\nb","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'a chooser with a C1 control|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a\u009bb","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'a chooser with a bidi override|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a‮b","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'a chooser hiding Unicode tag characters|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a\udb40\udc41\udb40\udc42b","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'a chooser with a line separator|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a\u2028b","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'a blank chooser|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"   ","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'a chooser with a non-ASCII letter|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"\u00d6sten \u00c5str\u00f6m","chosen_at":"2026-01-02T03:04:05Z"}}|accept'
    'a chooser with an emoji and its variation selector|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"A. Operator \u2764\ufe0f","chosen_at":"2026-01-02T03:04:05Z"}}|accept'
    'a chooser of variation selectors only|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"\ufe0f \ufe0e","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'a chooser with a noncharacter|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a\ufdd0b","chosen_at":"2026-01-02T03:04:05Z"}}|refuse'
    'no time of choice|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a"}}|refuse'
    'a time that is not UTC|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a","chosen_at":"2026-01-02T03:04:05+02:00"}}|refuse'
    'a time with a trailing newline|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z\n"}}|refuse'
    'a time out of range|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a","chosen_at":"9999-99-99T99:99:99Z"}}|refuse'
    'a day the month does not have|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a","chosen_at":"2026-02-29T00:00:00Z"}}|refuse'
    'a governance key beyond the three|{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"governed","chosen_by":"a","chosen_at":"2026-01-02T03:04:05Z","note":"x"}}|refuse'
  )
  obr_args=()
  obr_n=0
  for obr_row in "${obr_controls[@]}"; do
    obr_n=$((obr_n + 1))
    obr_rest="${obr_row#*|}"
    obr_body="${obr_rest%|*}"
    if [ "$obr_body" = "@symlink" ]; then
      printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[]}' >"$obr_tmp/$obr_n.target"
      ln -s "$obr_n.target" "$obr_tmp/$obr_n.json"
    else
      printf '%s' "$obr_body" >"$obr_tmp/$obr_n.json"
    fi
    obr_args+=(--file "$obr_tmp/$obr_n.json")
  done
  obr_own=0
  if [ -e .claude/onboarding.json ] || [ -L .claude/onboarding.json ]; then
    obr_own=1
    obr_args+=(--file .claude/onboarding.json)
  fi
  obr_rc=0
  obr_out="$(bash "$obr_script" validate "${obr_args[@]}" 2>&1)" || obr_rc=$?
  if [ "$obr_rc" -ne 1 ]; then
    echo "FAIL: negative control — record.sh validate exited $obr_rc on the built-in onboarding-record fixtures (want 1: some are malformed); the record check cannot be trusted, so no record was judged"
    printf '%s\n' "$obr_out" | sed 's/^/      /'
    obr_fail=1
  else
    obr_n=0
    for obr_row in "${obr_controls[@]}"; do
      obr_n=$((obr_n + 1))
      obr_name="${obr_row%%|*}"
      obr_want="${obr_row##*|}"
      obr_got=accept
      # A here-string, never `printf | grep -q`: under `set -o pipefail` an early
      # match closes the pipe, SIGPIPEs the writer, and the pipeline's 141 reads a
      # refusal as an acceptance (the same race as gate_falsification_check below).
      if grep -qF "onboard-record: $obr_tmp/$obr_n.json " <<<"$obr_out"; then obr_got=refuse; fi
      if [ "$obr_got" != "$obr_want" ]; then
        echo "FAIL: negative control — record.sh validate misjudged the built-in onboarding-record fixture for $obr_name (want $obr_want, got $obr_got); the record check cannot be trusted, so no record was judged"
        printf '%s\n' "$obr_out" | sed 's/^/      /'
        obr_fail=1
        break
      fi
    done
  fi
  rm -rf "$obr_tmp"

  if [ "$obr_fail" -eq 0 ]; then
    echo "ok:   negative control — record.sh validate judged every built-in onboarding-record fixture correctly ($obr_n, in one run: malformed refused, valid accepted), confirming the record check has teeth"
    if [ "$obr_own" -eq 0 ]; then
      echo "ok:   no .claude/onboarding.json in this repository — nothing to judge beyond the fixtures"
    # DEFERRED: AB#1082 (SR-9, verdict-by-absence-status-mask)
    elif grep -qF "onboard-record: .claude/onboarding.json " <<<"$obr_out"; then
      echo "FAIL: .claude/onboarding.json is refused by $obr_script:"
      printf '%s\n' "$obr_out" | grep -F "onboard-record: .claude/onboarding.json " | sed 's/^/      /'
      obr_fail=1
    else
      echo "ok:   .claude/onboarding.json is a well-formed onboarding/v1 record"
    fi
  fi
fi

if [ -f "$obr_script" ]; then
  obr_rc=0
  obr_why="$(bash "$obr_script" protects --gate-file templates/gate.json.example 2>&1)" || obr_rc=$?
  if [ "$obr_rc" -eq 0 ]; then
    echo "ok:   templates/gate.json.example protects .claude/onboarding.json"
  else
    echo "FAIL: record.sh protects does not confirm that templates/gate.json.example covers '.claude/onboarding.json' (exit $obr_rc) — an onboarded repo's rung record could be rewritten without a work item. Add '.claude/onboarding.json' to 'protected', or fix what is named below."
    printf '%s\n' "$obr_why" | sed 's/^/      /'
    obr_fail=1
  fi
fi
[ "$obr_fail" -eq 0 ] || fail=1

# AB#664 (REQ-383): scripts/install.sh lets an external skill sit in
# ~/.claude/skills (where Claude Code loads it in every session) only when the
# tracked artifact scripts/skills-allowlist.json names it; at the top
# governance rung anything else fails install.sh and install.sh --check. The
# artifact is therefore a security control, and this section holds it to the
# SAME predicate install.sh applies when it loads it: it sources install.sh and
# calls skills_allowlist_problems rather than keeping a second copy of the
# rules here (a retyped copy stays green after the original changes — the
# AB#535 lesson).
# Before the file is judged, built-in fixtures run through that predicate: each
# malformed one must be refused (exit 1, with a reason) and the valid one
# accepted. One misjudged fixture is one FAIL, and the file is not judged.
# THIS SECTION FAILS ON:
#   - install.sh cannot be sourced or does not define skills_allowlist_problems;
#   - a built-in fixture misjudged;
#   - the artifact refused by the predicate: missing, a symlink, not exactly
#     one JSON object, a repeated top-level key, a key other than schema, allow
#     and //, a schema other than skills-allowlist/v1, a // that is not a
#     string, or allow not an array of unique plain skill directory names (a
#     name with a trailing newline is refused too, although jq's `$` matches
#     before it);
#   - no `protected` glob in .claude/gate.json covering the artifact (an
#     allowlist that can change without a work item is not a control). Judged
#     with the gate's own matcher, hook_path_matches, so this check and the hook
#     cannot disagree about what a glob covers.
echo "== External-skills allowlist artifact is well-formed (scripts/skills-allowlist.json, AB#664) =="
sal_file="scripts/skills-allowlist.json"
sal_fail=0

# skills_allowlist_verdict <file> — install.sh's own predicate on <file>:
# prints the reason and exits 1 when the file is refused, exits 0 silently when
# it is accepted, and exits 70 when the predicate could not be reached. Sourced
# in a subshell with NO positional arguments: install.sh parses "$@" at source
# time, and this script's own arguments are not install.sh flags.
skills_allowlist_verdict() {
  local f="$1"
  (
    set --
    # shellcheck source=scripts/install.sh
    . scripts/install.sh >/dev/null 2>&1 || exit 70
    declare -F skills_allowlist_problems >/dev/null 2>&1 || exit 70
    skills_allowlist_problems "$f"
  )
}

if ! sal_tmp="$(mktemp -d "${TMPDIR:-/tmp}/vc-skills-allowlist.XXXXXX")"; then
  echo "FAIL: mktemp failed — the external-skills allowlist was not checked"
  sal_fail=1
else
  # <name>|<file body>|<want: refuse or accept>
  sal_controls=(
    'a valid allowlist|{"schema":"skills-allowlist/v1","allow":["team-skill","a.b_c"]}|accept'
    'an empty file||refuse'
    'a repeated allow key|{"schema":"skills-allowlist/v1","allow":["x"],"allow":[]}|refuse'
    'another top-level key|{"schema":"skills-allowlist/v1","allow":[],"skills":["x"]}|refuse'
    'a wrong schema|{"schema":"skills-allowlist/v0","allow":[]}|refuse'
    'allow not an array|{"schema":"skills-allowlist/v1","allow":"x"}|refuse'
    'a path as a name|{"schema":"skills-allowlist/v1","allow":["../x"]}|refuse'
    'a name with a trailing newline|{"schema":"skills-allowlist/v1","allow":["x\n"]}|refuse'
    'a repeated name|{"schema":"skills-allowlist/v1","allow":["x","x"]}|refuse'
  )
  sal_n=0
  for sal_row in "${sal_controls[@]}"; do
    sal_name="${sal_row%%|*}"
    sal_rest="${sal_row#*|}"
    sal_body="${sal_rest%|*}"
    sal_want="${sal_rest##*|}"
    printf '%s' "$sal_body" >"$sal_tmp/allow.json"
    sal_rc=0
    sal_why="$(skills_allowlist_verdict "$sal_tmp/allow.json")" || sal_rc=$?
    if { [ "$sal_want" = accept ] && { [ "$sal_rc" -ne 0 ] || [ -n "$sal_why" ]; }; } \
       || { [ "$sal_want" = refuse ] && { [ "$sal_rc" -ne 1 ] || [ -z "$sal_why" ]; }; }; then
      echo "FAIL: negative control — skills_allowlist_problems misjudged the built-in fixture for $sal_name (want $sal_want, got exit $sal_rc); the allowlist gate cannot be trusted, so $sal_file was not judged"
      sal_fail=1
      break
    fi
    sal_n=$((sal_n + 1))
  done
  rm -rf "$sal_tmp"

  if [ "$sal_fail" -eq 0 ]; then
    echo "ok:   negative control — skills_allowlist_problems judged all $sal_n built-in allowlist fixtures correctly (malformed refused, valid accepted), confirming the allowlist gate has teeth"
    sal_rc=0
    sal_why="$(skills_allowlist_verdict "$sal_file")" || sal_rc=$?
    if [ "$sal_rc" -eq 0 ]; then
      echo "ok:   $sal_file is a well-formed skills-allowlist/v1 artifact allowing $(jq '.allow | length' "$sal_file") external skill(s)"
    elif [ "$sal_rc" -eq 1 ]; then
      echo "FAIL: $sal_file $sal_why — install.sh reads it as an EMPTY allowlist and fails"
      sal_fail=1
    else
      echo "FAIL: $sal_file could not be judged — scripts/install.sh did not provide skills_allowlist_problems (exit $sal_rc)"
      sal_fail=1
    fi
  fi
fi

if ! declare -F hook_path_matches >/dev/null 2>&1 && [ -f home/hooks/lib.sh ]; then
  # shellcheck source=/dev/null
  . home/hooks/lib.sh
fi
sal_globs=()
while IFS= read -r sal_g; do
  [ -n "$sal_g" ] && sal_globs+=("$sal_g")
done < <(jq -r '.protected[]? | select(type == "string")' .claude/gate.json 2>/dev/null)
if ! declare -F hook_path_matches >/dev/null 2>&1; then
  echo "FAIL: home/hooks/lib.sh did not provide hook_path_matches — cannot judge whether $sal_file is protected"
  sal_fail=1
elif [ "${#sal_globs[@]}" -gt 0 ] && hook_path_matches "$sal_file" "${sal_globs[@]}"; then
  echo "ok:   .claude/gate.json protects $sal_file"
else
  echo "FAIL: .claude/gate.json declares no protected pattern covering '$sal_file' — the external-skills allowlist could be widened without a work item. Add '$sal_file' to 'protected'."
  sal_fail=1
fi
[ "$sal_fail" -eq 0 ] || fail=1

# AB#1039 (REQ-1030): the installed release is kept from an agent session by the
# sandbox, which every machine switches on from home/settings.base.json. A shared
# setting that turns it off, takes a command out of it or opens the release store
# for writing would take that away. install.sh refuses to put such a release into
# effect; this section refuses to make one. Both use one definition: the section
# sources install.sh and calls store_settings_problems, as the external-skills
# allowlist section does with its predicate, and keeps no list of its own.
# THIS SECTION FAILS ON:
#   - install.sh cannot be sourced or does not define store_settings_problems;
#   - a built-in fixture misjudged (no file is judged then);
#   - a shared settings file that is missing, or for which the function names a
#     setting. An unreadable file is one it names.
# What it cannot see is a machine: a path that is harmless as written here can lead
# into the store through a symlink there. install.sh judges that on the machine.
echo "== Shared settings keep the installed release out of a session's reach (AB#1039) =="
# spelled_homes <file> — every home a string of <file> holds, wherever in it: a
# release keeps its files below a directory named home/, so one path can hold two.
# A name ends at the next slash, and is also taken up to the first character that is
# rare in one. /root counts only where a path starts.
spelled_homes() {
  local all
  all="$(jq -r '.. | strings' "$1" 2>/dev/null | LC_ALL=C tr -s /)"
  LC_ALL=C grep -oE '(/Users|/home)/[^/]+' <<<"$all"
  LC_ALL=C grep -oE '(/Users|/home)/[A-Za-z0-9._-]+' <<<"$all"
  ! LC_ALL=C grep -qE '(^|[^A-Za-z0-9._/-])/root([/)]|$)' <<<"$all" || echo /root
}

# release_exposed_by <file> — the lines store_settings_problems prints for <file>,
# for a user whose home and store are in the usual places: a home of each platform,
# and each home the file itself spells out (spelled_homes). Exits 70 when the
# function cannot be reached. No positional arguments: see skills_allowlist_verdict.
release_exposed_by() {
  local f="$1" home
  while IFS= read -r home; do
    (
      set --
      # shellcheck disable=SC2030  # for this subshell alone, on purpose
      HOME="$home"
      # shellcheck source=scripts/install.sh
      . scripts/install.sh >/dev/null 2>&1 || exit 70
      declare -F store_settings_problems >/dev/null 2>&1 || exit 70
      STORE="$HOME/.claude-harness" STORE_PHYS="$HOME/.claude-harness"
      store_settings_problems <"$f"
    ) || return 70
  done < <(printf '%s\n' /Users/nobody-here /home/nobody-here; spelled_homes "$f" | sort -u)
}

reb_fail=0
if ! reb_tmp="$(mktemp -d "${TMPDIR:-/tmp}/vc-release-exposed.XXXXXX")"; then
  echo "FAIL: mktemp failed — no shared settings file was judged for what it opens to a session"
  reb_fail=1
else
  # <name>|<settings>|<the setting that must be named, or nothing>
  # shellcheck disable=SC2016  # variables as they are spelled in the settings
  reb_controls=(
    'the sandbox on, the shipped write list|{"sandbox":{"enabled":true,"filesystem":{"allowWrite":["${PROJECT_DIR}","${TMPDIR}","$HOME/.claude/gate-log.jsonl"]}}}|'
    'the sandbox off|{"sandbox":{"enabled":false}}|sandbox.enabled'
    'no sandbox block|{"permissions":{}}|sandbox'
    'an excluded command|{"sandbox":{"enabled":true,"excludedCommands":["bash"]}}|sandbox.excludedCommands'
    'a write grant on the home directory|{"sandbox":{"enabled":true,"filesystem":{"allowWrite":["~/**"]}}}|sandbox.filesystem.allowWrite'
    'a write grant on a release'"'"'s content in a home it spells out|{"sandbox":{"enabled":true,"filesystem":{"allowWrite":["/Users/some.one/.claude-harness/current/home/hooks"]}}}|sandbox.filesystem.allowWrite'
    'a sandbox key it does not know|{"sandbox":{"enabled":true,"newKey":true}}|sandbox.newKey'
  )
  for reb_row in "${reb_controls[@]}"; do
    reb_name="${reb_row%%|*}" reb_want="${reb_row##*|}" reb_body="${reb_row#*|}"
    printf '%s' "${reb_body%|*}" >"$reb_tmp/settings.json"
    reb_rc=0
    reb_got="$(release_exposed_by "$reb_tmp/settings.json")" || reb_rc=$?
    reb_first="${reb_got%%$'\n'*}"
    if [ "$reb_rc" -ne 0 ] || [ "${reb_first%% *}" != "$reb_want" ]; then
      echo "FAIL: negative control — store_settings_problems misjudged the built-in settings fixture for $reb_name (exit $reb_rc); no shared settings file was judged"
      reb_fail=1
      break
    fi
  done
  rm -rf "$reb_tmp"
  if [ "$reb_fail" -eq 0 ]; then
    echo "ok:   negative control — store_settings_problems judged all ${#reb_controls[@]} built-in settings fixtures correctly (the shipped shape passes, each weakened one is named), confirming the check below has teeth"
    for reb_file in home/settings.base.json settings.json settings.example.json; do
      if [ ! -f "$reb_file" ]; then
        echo "FAIL: $reb_file not found — cannot verify it keeps the installed release out of a session's reach"
        reb_fail=1
        continue
      fi
      reb_rc=0
      reb_got="$(release_exposed_by "$reb_file")" || reb_rc=$?
      if [ "$reb_rc" -ne 0 ]; then
        echo "FAIL: $reb_file could not be judged — scripts/install.sh did not provide store_settings_problems (exit $reb_rc)"
        reb_fail=1
      elif [ -z "$reb_got" ]; then
        echo "ok:   $reb_file keeps the sandbox on and opens neither the release store nor a link into it"
      else
        while IFS= read -r reb_line; do
          echo "FAIL: $reb_file: $(LC_ALL=C tr -cd '[:print:]' <<<"$reb_line") — a release with it is refused by install.sh; take it out"
        done < <(sort -u <<<"$reb_got")
        reb_fail=1
      fi
    done
  fi
fi
[ "$reb_fail" -eq 0 ] || fail=1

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

# TAP puts everything after the first '#' on a result line into a comment,
# and a genuine SKIP or TODO directive ("# skip ...", "# TODO ...") lives
# there too. bats emits the test's own name verbatim before that '#', so a
# test whose NAME itself contains '#' produces a TAP line
# record-verification.sh's parser cannot safely tell apart from a real
# directive (AB#533) — the parser alone has no way to distinguish
# "description that happens to end in '# skip'" from "this test was actually
# skipped" (and without this lint, that ambiguity runs the other way too: a
# passing test merely described with a literal '# skip' in its name would be
# spuriously scored as unverified). Forbid the character at the source
# instead of trying to out-parse it downstream.
echo "== Test-name TAP-comment contract (record-verification.sh parser) =="
# bats_test_names <file> / test_name_has_hash <name> — the SINGLE source of
# truth for "what test names does this file declare" and "does a name
# contain '#'", used by both the real loop below AND its own negative
# control (the AB#535 lesson: a control that retypes its own extraction
# pipeline and predicate can stay green after these regress).
bats_test_names() {
  grep -oE '@test "[^"]*"' "$1" | sed -E 's/^@test "//; s/"$//'
}
test_name_has_hash() { [[ "$1" == *"#"* ]]; }

hash_contract=0
while IFS= read -r -d '' f; do
  while IFS= read -r name; do
    [ -z "$name" ] && continue
    if test_name_has_hash "$name"; then
      echo "FAIL: $f: test name \"$name\" contains '#', which TAP renders as a comment/directive"
      echo "      record-verification.sh cannot distinguish a name ending in '# skip'-shaped text from a genuine skip directive"
      hash_contract=1
    fi
  done < <(bats_test_names "$f")
done < <(find "$req_bats_dir" -name '*.bats' -print0 2>/dev/null)
if [ "$hash_contract" -eq 0 ]; then
  echo "ok:   no @verifies test name under $req_bats_dir contains '#'"
else
  fail=1
fi

# Negative control: prove bats_test_names / test_name_has_hash — the SAME
# functions the loop above calls — actually fire on a fixture test name,
# using an isolated mktemp dir — never tests/requirements/ — so a
# concurrent validate-config.sh run scanning the real suite can never
# observe it (the AB#544 lesson).
hash_neg_dir="$(mktemp -d "${TMPDIR:-/tmp}/validate-config-hash-neg-dir.XXXXXX")"
printf '@test "REQ-1: does a thing # skip-shaped" {\n  true\n}\n' >"$hash_neg_dir/fixture.bats"
hash_neg_hit=0
while IFS= read -r hn_name; do
  [ -z "$hn_name" ] && continue
  test_name_has_hash "$hn_name" && hash_neg_hit=1
done < <(bats_test_names "$hash_neg_dir/fixture.bats")
if [ "$hash_neg_hit" -eq 1 ]; then
  echo "ok:   negative control — bats_test_names/test_name_has_hash catch a fixture test name containing '#', confirming the TAP-comment scan above has teeth"
else
  echo "FAIL: negative control — bats_test_names/test_name_has_hash did not catch a fixture test name containing '#'; the TAP-comment scan above cannot be trusted"
  fail=1
fi
rm -rf "$hash_neg_dir"

# =============================================================================
# Temporary files are made under TMPDIR (AB#869)
# =============================================================================
#
# macOS mktemp called WITHOUT a template ignores TMPDIR and creates its file
# under the per-user /var/folders directory. Inside the agent sandbox that
# directory is not writable, so every template-less call fails with
# "Operation not permitted" and the script or test around it dies in setup.
# GNU mktemp honours TMPDIR, so CI never sees the defect. The fix is one
# spelling everywhere: a template under TMPDIR,
#   mktemp [-d] "${TMPDIR:-/tmp}/<name>.XXXXXX"
# and this gate keeps it that way.
#
# What it scans: every file under scripts/, home/ and tests/ that is shell
# (named *.sh, *.bash, *.bats or *.zsh, or whose first line is a sh/bash/zsh/
# bats shebang) and every fenced code block in a *.md file there whose info
# string is sh, bash, shell, zsh, console or empty (the blocks an agent runs).
# Heredoc bodies and quoted `-c` scripts are part of the shell file, so a call
# embedded in either is seen.
#
# What counts as a call: the word mktemp — bare, path-qualified
# (/usr/bin/mktemp), backslash-escaped (\mktemp) or quoted as the command word
# ("mktemp", 'mktemp') — in COMMAND POSITION: at the start of the
# (comment-stripped) line; after one of ( ) ` ; | & { ! (so a case arm
# `foo) mktemp` counts); after one of the keywords then/do/else/elif/if/while/
# until/exec/command/time; after the bats `run` prefix and its -N / ! /
# --flag options; after one or more NAME=value assignment prefixes; after a
# command wrapper — env, nice, nohup, timeout, xargs, builtin or eval, bare or
# path-qualified, itself in command position — and its options (-flags,
# numbers and durations, NAME=value, an UPPERCASE name such as env -u FOO);
# or right after the opening quote of a `-c` script (bash -c, sh -c,
# bash -lc ...) or of an eval string — followed by whitespace, a separator, a
# quote, a redirection or the end of the line.
#
# What makes a call templated: its OWN arguments — read word by word, honouring
# quotes, ${...} and $(...), up to the unquoted ) ; | & or backtick (or the
# closing quote of its `-c` script) that ends the call, redirection targets
# and the directory after -p excluded — include a non-option word carrying a
# literal XXX outside a parameter name, and no option carries -t.
# `mktemp -t prefix.XXXXXX` is template-less here: on macOS -t writes under
# /var/folders whatever TMPDIR says, the same defect. An XXX that belongs to a
# second call, a redirection, the -p directory, a parameter name ("$LOG_XXX")
# or a later word on the line does not count for the call.
#
# What it does NOT see (disclosed, not assumed covered): files outside the
# three trees (docs/, templates/, .github/, the repo root); languages other
# than shell, and shell carried in JSON (hook commands); extensionless files
# whose shebang names another shell (dash, ksh) or ends in CR, and *.ksh
# files; prose and markdown outside an executable fence, fences whose info
# string is not one of those listed (Bash, shell-session, bats), indented code
# blocks, and nested, long or block-quoted fences; whole-line `#` comments and
# anything after a blank-preceded `#` (so a call AFTER a quoted " #" on the
# same line is missed); a template on a continuation line, or held in a
# variable (both flagged, fail-closed: put the literal template on the mktemp
# line); WHERE the template points (a cwd-relative or /tmp template passes); a
# call reached through a variable or alias (cmd=mktemp; $cmd), through a
# wrapper not listed above (sudo, doas, stdbuf, a function) or through a
# wrapper option that takes a lowercase argument (sudo -u bob); a console
# `$ ` prompt; and any read failure inside the find below (its errors are
# discarded; the scan-count floor is the only guard).
# What it flags that is NOT a call (fail-closed, no per-line opt-out — reword,
# or assemble the word at run time as the control below does): a heredoc body
# or other prose line inside a shell file or runnable fence that begins with
# the word; a case pattern line that begins `mktemp)`; an array element
# a=(mktemp ...) or a=("mktemp" ...).
# DEFERRED: AB#928 — remaining mktemp-gate detection gaps, TMPDIR semantics, hardcoded /tmp test paths
mktemp_untemplated_scan() {
  # Output protocol: one H<TAB>file:line: text per line holding a
  # template-less call, then N<TAB>count-of-files-scanned once at the end.
  # Nothing is trusted unless awk exits 0 AND printed the N line. LC_ALL=C:
  # every awk reads bytes. The single quote arrives as -v sq, not as a regex
  # escape, so BWK awk (macOS), mawk and gawk all read the program the same way.
  LC_ALL=C awk -v sq="'" '
    BEGIN {
      # a path prefix glued to the word (/usr/bin/), and a NAME=value
      # assignment word ending the prefix (value bare, "..." or single-quoted)
      pathre = "[^ \t;|&()`<>=\"" sq "]*/$"
      asgre = "(^|[ \t])[A-Za-z_][A-Za-z0-9_]*=([^ \t\"" sq "]|\"[^\"]*\"|" sq "[^" sq "]*" sq ")*$"
      # a command wrapper (bare or path-qualified) that runs the word after
      # its options: -flags, numbers/durations, NAME=value, an UPPERCASE name
      wrapre = "(^|[ \t;|&(){}`!])([^ \t;|&()`<>=\"" sq "]*/)?(env|nice|nohup|timeout|xargs|builtin|eval)([ \t]+(-[^ \t]*|[0-9][^ \t]*|[A-Za-z_][A-Za-z0-9_]*=[^ \t]*|[A-Z_][A-Z0-9_]*))*$"
    }
    # cmdpos(pre): is the text before the word a command position?
    function cmdpos(pre,   blank, c) {
      while (1) {
        blank = (pre ~ /[ \t]$/)
        sub(/[ \t]+$/, "", pre)
        if (pre == "") return 1
        if (pre ~ /[()`;|&{!]$/) return 1
        if (!blank) {
          c = substr(pre, length(pre), 1)
          if ((c == "\"" || c == sq) && substr(pre, 1, length(pre) - 1) ~ /((^|[ \t])-[A-Za-z]*c|(^|[^A-Za-z0-9_])eval)[ \t]+$/) return 1
          if (c == "/" && match(pre, pathre)) { pre = substr(pre, 1, RSTART - 1); continue }
          return 0
        }
        if (pre ~ /(^|[^A-Za-z0-9_])(then|do|else|elif|if|while|until|exec|command|time)$/) return 1
        # bats run is a function, never inside a quoted string: prose such as
        # echo "then run it" is not a call
        if (pre ~ /(^|[^A-Za-z0-9_])run([ \t]+(-[A-Za-z0-9=-]*|!))*$/) return (openq(pre) == "")
        if (match(pre, asgre)) { pre = substr(pre, 1, RSTART - 1) " "; continue }
        # a wrapper counts only where it is itself in command position, so
        # prose such as echo "use env mktemp" is not a call
        if (match(pre, wrapre)) {
          c = substr(pre, RSTART, 1)
          if (c ~ /[;|&(){}`!]/) pre = substr(pre, 1, RSTART)
          else if (c ~ /[ \t]/) pre = substr(pre, 1, RSTART - 1)
          else pre = ""
          pre = pre " "
          continue
        }
        return 0
      }
    }
    # openq(s): the quote left open at the end of s ("" when none). $( and (
    # start a fresh quoting context, as they do in the shell.
    function openq(s,   n, i, c, cur, stk) {
      n = length(s); cur = ""; stk = ""
      for (i = 1; i <= n; i++) {
        c = substr(s, i, 1)
        if (cur == sq) { if (c == sq) cur = ""; continue }
        if (c == "\\") { i++; continue }
        if (c == "$" && substr(s, i + 1, 1) == "(") { stk = stk (cur == "" ? "n" : "d"); cur = ""; i++; continue }
        if (cur == "" && c == "(") { stk = stk "n"; continue }
        if (cur == "" && c == ")" && stk != "") { cur = (substr(stk, length(stk), 1) == "d") ? "\"" : ""; stk = substr(stk, 1, length(stk) - 1); continue }
        if (c == "\"") { cur = (cur == "\"") ? "" : "\""; continue }
        if (c == sq && cur == "") cur = sq
      }
      return cur
    }
    # wend(): close the argument word being read. A redirection target, and
    # the directory after a -p option, are dropped; an option carrying -t
    # marks the call; any other word with a literal XXX outside a parameter
    # name ($LOG_XXX, ${TMPL_XXX}) is its template.
    function wend(   t) {
      if (w_have) {
        if (w_skip) w_skip = 0
        else if (w_cur ~ /^-/) {
          if (w_cur ~ /^-[A-Za-z]*t/) w_tflag = 1
          else if (w_cur ~ /^-[A-Za-z]*p$/) w_skip = 1
        } else {
          t = w_cur
          gsub(/\$\{[^}]*\}/, "", t); gsub(/\$[A-Za-z_][A-Za-z0-9_]*/, "", t)
          if (t ~ /XXX/) w_tmpl = 1
        }
      }
      w_cur = ""; w_have = 0
    }
    # untemplated(s, q): read the arguments of ONE call (s is the text after
    # the word; q is the quote its -c script was opened with, if any) and
    # say whether the call lacks a usable template.
    function untemplated(s, q,   n, i, c, nx, dq, inq, stk) {
      n = length(s); i = 1; dq = 0; inq = 0; stk = ""
      w_cur = ""; w_have = 0; w_skip = 0; w_tmpl = 0; w_tflag = 0
      while (i <= n) {
        c = substr(s, i, 1)
        if (inq) { w_cur = w_cur c; if (c == sq) inq = 0; i++; continue }
        if (c == "\\") { w_cur = w_cur substr(s, i, 2); w_have = 1; i += 2; continue }
        nx = substr(s, i + 1, 1)
        if (c == "$" && (nx == "(" || nx == "{")) { stk = stk (nx == "(" ? ")" : "}"); w_cur = w_cur c nx; w_have = 1; i += 2; continue }
        if (stk != "" && c == substr(stk, length(stk), 1)) { stk = substr(stk, 1, length(stk) - 1); w_cur = w_cur c; i++; continue }
        if (c == "\"") {
          if (!dq && stk == "" && q == "\"") break
          dq = !dq; w_cur = w_cur c; w_have = 1; i++; continue
        }
        if (dq || stk != "") { w_cur = w_cur c; w_have = 1; i++; continue }
        if (c == sq) { if (q == sq) break; inq = 1; w_cur = w_cur c; w_have = 1; i++; continue }
        if (c == " " || c == "\t") { wend(); i++; continue }
        if (c ~ /[);|&`]/) break
        if (c == "<" || c == ">") {
          wend()
          while (i <= n && (substr(s, i, 1) == "<" || substr(s, i, 1) == ">")) i++
          if (substr(s, i, 1) == "&") { i++; while (i <= n && substr(s, i, 1) ~ /[0-9-]/) i++ }
          else w_skip = 1
          continue
        }
        w_cur = w_cur c; w_have = 1; i++
      }
      wend()
      return (!w_tmpl || w_tflag)
    }
    # iscall(b, a): the word, with b before it and a after it, is a call
    # with no usable template.
    function iscall(b, a) {
      return ((a == "" || a ~ /^[ \t);|&`"<>]/ || substr(a, 1, 1) == sq) \
        && cmdpos(b) && untemplated(a, openq(b)))
    }
    FNR == 1 {
      mode = 0; fence = ""
      if (FILENAME ~ /\.md$/) mode = 2
      else if (FILENAME ~ /\.(sh|bash|bats|zsh)$/) mode = 1
      else if ($0 ~ /^#!.*([^A-Za-z0-9_]|^)(sh|bash|zsh|bats)([ \t]|$)/) mode = 1
      if (mode) scanned++
    }
    mode == 0 { next }
    mode == 2 {
      if (fence == "") {
        if (match($0, /^[ \t]*(```|~~~)/)) {
          fence = substr($0, RSTART + RLENGTH - 3, 3)
          info = substr($0, RSTART + RLENGTH)
          sub(/^[`~ \t]*/, "", info); sub(/[^A-Za-z0-9_-].*$/, "", info)
          runnable = (info ~ /^(sh|bash|shell|zsh|console)?$/)
        }
        next
      }
      if (index($0, fence) && $0 ~ /^[ \t]*(```|~~~)/) { fence = ""; next }
      if (!runnable) next
    }
    {
      line = $0
      if (line ~ /^[ \t]*#/) next
      sub(/[ \t]#.*$/, "", line)
      rest = line; pre = ""
      while ((i = index(rest, "mktemp")) > 0) {
        before = pre substr(rest, 1, i - 1)
        after = substr(rest, i + 6)
        # the word as written, then as a backslash-escaped (\mktemp) or a
        # quoted (double- or single-quoted) command word
        c = substr(before, length(before), 1); b2 = substr(before, 1, length(before) - 1)
        if (iscall(before, after) \
            || (c == "\\" && iscall(b2, after)) \
            || ((c == "\"" || c == sq) && substr(after, 1, 1) == c && iscall(b2, substr(after, 2)))) {
          print "H\t" FILENAME ":" FNR ": " $0; break
        }
        pre = before "mktemp"; rest = after
      }
    }
    END { print "N\t" scanned + 0 }
  ' "$@"
}

# mktemp_gate_verdict MIN_FILES FILE... — the section's verdict over FILE...:
# prints its ok:/FAIL: lines and returns 1 when the gate fails (a template-less
# call, an incomplete scan, or fewer than MIN_FILES shell/markdown files seen),
# 0 when it passes. The gate below and its negative control both call it.
mktemp_gate_verdict() {
  local min="$1" out="" rc=0 scanned hits h
  shift
  if [ "$#" -eq 0 ]; then
    echo "FAIL: the template-less mktemp scan was given no files — it is not looking where it should"
    return 1
  fi
  out="$(mktemp_untemplated_scan "$@")" || rc=$?
  scanned="$(printf '%s\n' "$out" | sed -n 's/^N	//p')"
  if [ "$rc" -ne 0 ] || [ -z "$scanned" ]; then
    echo "FAIL: the template-less mktemp scan did not complete (awk exit $rc) — nothing it printed can be trusted"
    return 1
  fi
  if [ "$scanned" -lt "$min" ]; then
    echo "FAIL: the template-less mktemp scan examined only $scanned shell/markdown files — it is not looking where it should"
    return 1
  fi
  hits="$(printf '%s\n' "$out" | sed -n 's/^H	//p')"
  if [ -z "$hits" ]; then
    echo "ok:   no template-less mktemp in scripts/, home/ or tests/ ($scanned shell/markdown files scanned)"
    return 0
  fi
  while IFS= read -r h; do echo "FAIL: $h"; done <<<"$hits"
  echo "      ^ macOS mktemp without a template (or with -t) ignores TMPDIR and"
  echo "        writes under /var/folders, which the agent sandbox cannot write. Give"
  echo "        every call a template under TMPDIR: mktemp [-d] \"\${TMPDIR:-/tmp}/<name>.XXXXXX\""
  return 1
}

echo "== No template-less mktemp in scripts/, home/ or tests/ (AB#869) =="
mt_files=()
while IFS= read -r -d '' f; do mt_files+=("$f"); done \
  < <(find ./scripts ./home ./tests -type f -print0 2>/dev/null)
if [ "${#mt_files[@]}" -eq 0 ]; then
  mktemp_gate_verdict 50 || fail=1
elif ! mktemp_gate_verdict 50 "${mt_files[@]}"; then
  fail=1
fi

# Negative control: prove mktemp_gate_verdict — the SAME function the check
# above calls — FAILS (returns 1) naming exactly the template-less calls in a
# fixture, one line per call shape it claims to see, and PASSES (returns 0) on
# a fixture holding only its decoys (templated calls in each of those shapes,
# a comment, prose in an echo, an assignment of the path, prose outside a
# markdown fence). The fixtures live in an isolated temp dir, never under the
# scanned trees, and the word is assembled at run time so this file never
# holds a literal template-less call of its own.
mt_neg_dir="$(mktemp -d "${TMPDIR:-/tmp}/validate-config-mktemp-neg.XXXXXX")"
mt_w="mk"; mt_w="${mt_w}temp"
# shellcheck disable=SC2016 # single-quoted on purpose: literal fixture text, never meant to expand
mt_t='"${TMPDIR:-/tmp}/ok.XXXXXX"'
{
  printf '%s\n' '#!/usr/bin/env bash'
  printf '%s\n' "a=\"\$($mt_w)\""
  printf '%s\n' "c=\$($mt_w -d 2>/dev/null || $mt_w -d -t tag)"
  printf '%s\n' "bash -c '$mt_w -u'"
  printf '%s\n' "e=\$($mt_w) f=\$($mt_w -d $mt_t)"
  printf '%s\n' "g=\$($mt_w 2>\"\$LOG_XXX\")"
  printf '%s\n' "h=\$($mt_w -t h.XXXXXX)"
  printf '%s\n' "run $mt_w -d"
  printf '%s\n' "TMPDIR=/x $mt_w -d"
  printf '%s\n' "i=\$(/usr/bin/$mt_w)"
  printf '%s\n' "case \$x in a) $mt_w -d ;; esac"
  printf '%s\n' "bash -c \"$mt_w\""
  printf '%s\n' "sh -c '$mt_w'"
  printf '%s\n' "bash -lc '$mt_w -d'"
  printf '%s\n' "env -i PATH=/x $mt_w -d"
  printf '%s\n' "timeout 10 $mt_w -d"
  printf '%s\n' "find . | xargs -0 $mt_w"
  printf '%s\n' "y=\$(\"$mt_w\" -d)"
  printf '%s\n' "\\$mt_w -d"
  printf '%s\n' "eval \"$mt_w -d\""
  printf '%s\n' "m=\$($mt_w -d -p \"\$LOG_XXX\")"
  printf '%s\n' "n=\$($mt_w \"\$TMPL_XXX\")"
} >"$mt_neg_dir/fixture.sh"
{
  printf '%s\n' '#!/usr/bin/env bash'
  printf '%s\n' "# a comment naming $mt_w -d is prose"
  printf '%s\n' "b=\"\$($mt_w -d $mt_t)\""
  printf '%s\n' "echo \"an isolated $mt_w fixture\""
  printf '%s\n' "j=\$($mt_w -d $mt_t) k=\$($mt_w $mt_t)"
  printf '%s\n' "p=\$($mt_w -d 2>/dev/null $mt_t)"
  printf '%s\n' "run $mt_w -d $mt_t"
  printf '%s\n' "LC_ALL=C $mt_w -d $mt_t"
  printf '%s\n' "q=\$(/usr/bin/$mt_w $mt_t)"
  printf '%s\n' "case \$x in a) $mt_w -d $mt_t ;; esac"
  printf '%s\n' "bash -c '$mt_w -d $mt_t'"
  printf '%s\n' "cmd=/usr/bin/$mt_w"
  printf '%s\n' "${mt_w}_helper -d"
  printf '%s\n' "command -v $mt_w >/dev/null"
  printf '%s\n' "echo \"eval $mt_w\""
  printf '%s\n' "env -i PATH=/x $mt_w -d $mt_t"
  printf '%s\n' "y=\$(\"$mt_w\" -d $mt_t)"
  printf '%s\n' "m=\$($mt_w -d -p \"\$TMPDIR\" $mt_t)"
} >"$mt_neg_dir/clean.sh"
{
  printf '%s\n' "$mt_w -d at the start of a prose line"
  printf '%s\n' '```sh'
  printf '%s\n' "d=\"\$($mt_w)\""
  printf '%s\n' '```'
  printf '%s\n' '```json'
  printf '%s\n' "$mt_w -d"
  printf '%s\n' '```'
} >"$mt_neg_dir/fixture.md"
mt_neg_rc=0
mt_neg_out="$(mktemp_gate_verdict 3 "$mt_neg_dir/fixture.sh" "$mt_neg_dir/clean.sh" "$mt_neg_dir/fixture.md")" || mt_neg_rc=$?
mt_neg_got="$(printf '%s\n' "$mt_neg_out" | sed -n 's/^FAIL: [^:]*\/\([a-z]*\.[a-z]*:[0-9]*\):.*/\1/p' | tr '\n' ' ')"
mt_neg_want="fixture.sh:2 fixture.sh:3 fixture.sh:4 fixture.sh:5 fixture.sh:6 fixture.sh:7 fixture.sh:8 fixture.sh:9 fixture.sh:10 fixture.sh:11 fixture.sh:12 fixture.sh:13 fixture.sh:14 fixture.sh:15 fixture.sh:16 fixture.sh:17 fixture.sh:18 fixture.sh:19 fixture.sh:20 fixture.sh:21 fixture.sh:22 fixture.md:3 "
mt_pos_rc=0
mt_pos_out="$(mktemp_gate_verdict 1 "$mt_neg_dir/clean.sh")" || mt_pos_rc=$?
if [ "$mt_neg_rc" -eq 1 ] && [ "$mt_neg_got" = "$mt_neg_want" ] \
  && [ "$mt_pos_rc" -eq 0 ] && [ "${mt_pos_out#ok:}" != "$mt_pos_out" ]; then
  echo "ok:   negative control — mktemp_gate_verdict fails on a fixture naming exactly its 21 template-less call shapes and one markdown sh-fence call, and passes a fixture of their templated twins and decoys"
else
  echo "FAIL: negative control — mktemp_gate_verdict returned $mt_neg_rc flagging [${mt_neg_got}] (want 1 flagging [${mt_neg_want}]) and returned $mt_pos_rc on the decoys (want 0); the template-less mktemp gate above cannot be trusted"
  fail=1
fi
rm -rf "$mt_neg_dir"

# =============================================================================
# jq runs HOME-neutral (AB#1054)
# DEFERRED: AB#1091 (SR-6, SR-7, R9, R8)
# =============================================================================
#
# jq loads $HOME/.jq into every program it compiles, and a definition there
# replaces a builtin, so a ~/.jq could change any verdict a gate reaches with
# jq. home/hooks/jq-neutral.sh defines ONE shell function `jq` that runs the
# binary with HOME=/dev/null; this section holds that every jq a shell file of
# the harness runs is that function.
#
# THE SCAN (jqn_check). Every *.sh under scripts/, home/hooks/ and home/skills/
# is lexed as bash reads it (jqn_scan, one awk pass): comments, single- and
# double-quoted text, $'...', ${...}, the body of a quoted here-document, and
# the literal text of an unquoted one are NOT commands, so a jq there is never
# judged; $(...), `...`, <(...) and >(...) ARE, wherever they sit (in a
# double-quoted string or an unquoted here-document too). Arithmetic commands
# (( ... )), the header of a C-style for ((...)) and $(( ... )) are arithmetic:
# a << in them is a shift, never a here-document. After `time`, its options
# (-p, --) are skipped to the command word. A JQ COMMAND WORD is the first word
# of a simple command after its assignments and redirections, with quotes
# removed ('jq', "jq" and \jq are all jq). A file is accepted when:
#   * it has no jq command word, and none of the refused shapes below; or
#   * it sources jq-neutral.sh, or a lib.sh that itself sources jq-neutral.sh
#     (the file its source line NAMES, resolved: a leading $VAR is the scanned
#     file's own directory, "." and ".." segments are folded, and the result
#     must be a scanned file that sources jq-neutral.sh), before its first jq
#     command word:
#     a `.`/`source` at the top level of the file, outside any function, if,
#     loop, case, { } or ( ), that is the first command of its list, or comes
#     only after a test of that same file's existence (`[ ! -f P ] || . P`,
#     `[ -f P ] && . P`) — a source that may not run when its file is there
#     does not count; and
#   * the only refused shape in it is one the allowlist names, by file,
#     enclosing function and shape: _fb_jq (scripts/feedback/lib.sh) and
#     _rec_jq (scripts/onboard/record.sh), which `exec jq` from a fixed
#     working directory with HOME at a harness directory holding no .jq, for
#     the text rules' include. An allowlist entry that matches nothing fails.
#     One more definition of a function named jq is let stand: JQN_DEFINITION
#     itself, line for line, once, in a file JQN_INLINE names (home/hooks/lib.sh
#     and scripts/forge/lib.sh, whose fallback it is); an entry whose file holds
#     no such line fails too.
# REFUSED, wherever they appear: the routes bash takes AROUND a function —
#   [command]  `command jq`, `builtin jq`, and `command -v jq` (a presence check
#              that finds the function: it must be `type -P jq`);
#   [exec]     `exec jq`;
#   [path]     a command word that is a path to jq (/usr/bin/jq, "$d/jq");
#   [launcher] jq, or a path to it, as an ARGUMENT of any command but the few
#              that do not run their arguments (NOARGRUN: type, printf, echo,
#              grep, [, test, for, chmod, ... and the jq wrappers, and find
#              unless after -exec/-execdir/-ok): env, xargs, find -exec, timeout,
#              nice, sudo, sandbox-exec, arch, ssh, bwrap, ... and any other
#              program that could run it. A launcher in front of one of those
#              commands (timeout 5 grep jq f, xargs echo jq) is let through;
#   [lexer]    a file the lexer cannot read to a clean end: it finishes inside a
#              here-document, a $( ), backtick, quote or ${ } context, or an
#              arithmetic command, or meets a (( ... ) ... that bash reads as
#              nested subshells. Such a file is not judged by it at all;
#   [shell]    jq inside an argument of a child shell (bash -c, sh -c, eval,
#              also behind a launcher: xargs sh -c, find -exec sh -c), or in a
#              here-document fed to one, directly or down its pipeline — a
#              child shell does not inherit the function;
#   [fndef]    a function named jq other than the neutral one;
#   [unset]    `unset jq` / `unset -f jq`;
#   [no-source] / [late-source]  a jq command word before any qualifying source.
# The scan does NOT see (stated, not guessed): a command word built at run time
# ("$cmd" holding jq or a path to it, eval of a variable, `command -v "$t"` in a
# loop over tool names); a script handed to a shell other than by a literal
# argument or a here-document (`printf %s "$s" | bash`); jq named only in a trap
# string or a coproc; a sourced path it cannot resolve (a source line is
# judged by its last path component, so `. "$x/jq-neutral.sh"` counts whatever
# $x is — the copies check below holds what such a file may contain, not where
# $x points); jq run by a file outside these three trees, or by a non-shell
# program; and jq in the fenced shell blocks of SKILL.md and references/*.md,
# which the agent runs in its own shell (AB#1079). Nor does it check that a
# sourced file exists when the script runs: the harness guards each source with
# `[ ! -f P ] ||` (a partial copy of a directory still runs; bash 3.2 under
# `set -e` exits on a `.` of a missing file, `|| true` or not). When the file is
# missing, the two lib.sh files that carry the shared jq (home/hooks/lib.sh,
# scripts/forge/lib.sh) define the same one-line function inline, so every hook
# and every forge script stays neutral; a script that sources jq-neutral.sh
# ITSELF (the boards, the skills, the governance and drain scripts) reaches them
# through a projection SYMLINK, which resolves into this tree, so only a partial
# copy of the tree lacks the file — and then jq is the bare binary there. The
# copies check holds the files present in the tree, `install.sh --check` the
# projected ones. The source guard's path is compared as lexed, each $(...) in
# it read as one "$". It is a lexer, not bash: a construct it misreads could
# hide a call, though a file it cannot read to a clean end is refused ([lexer]);
# known misreadings are all in the refusing direction (an array subscript with a
# shift, v[1<<2]=3, reads as a here-document and so is refused at the end of the
# file). A directory a source names by a variable that does not hold the scanned
# file's own directory is read as that directory. The decoy control below holds
# the constructs this tree uses, and docs/security.md states the residual.
#
# THE COPIES. home/hooks/jq-neutral.sh is the original and must hold exactly
# JQN_DEFINITION as its one line besides comments and blank lines. A projected unit that cannot reach home/hooks/ by its own
# resolved path carries a copy beside it (JQN_COPIES: scripts/forge/, which
# install.sh projects into ~/.claude/forge file by file); every jq-neutral.sh
# under scripts/ and home/ must be byte-equal to the original.
echo "== jq runs HOME-neutral (AB#1054) =="
JQN_ORIGINAL="home/hooks/jq-neutral.sh"
JQN_COPIES="scripts/forge/jq-neutral.sh"
# shellcheck disable=SC2016  # the definition is matched as text, not expanded
JQN_DEFINITION='jq() { HOME=/dev/null command jq "$@"; }'
JQN_ALLOWLIST='scripts/feedback/lib.sh|_fb_jq|exec
scripts/onboard/record.sh|_rec_jq|exec'
# The one other definition of a function named jq the scan lets stand: the
# neutral definition itself, JQN_DEFINITION, line for line, once, in each file
# listed here. These two files source jq-neutral.sh from beside them, and when
# it is not there (a stale projection: ~/.claude/forge holds lib.sh before
# install.sh has linked jq-neutral.sh) they define the same function inline,
# rather than let every jq fall back to the binary that loads ~/.jq.
JQN_INLINE='home/hooks/lib.sh
scripts/forge/lib.sh'

# jqn_scan <file>... — the lexer (see the section header). Prints, per file:
#   R<TAB>file<TAB>line<TAB>shape<TAB>why   a refused shape
#   A<TAB>file<TAB>line<TAB>shape<TAB>fn    a refused shape the allowlist names
#   U<TAB>file<TAB>line                     its first jq command word
#   N|L<TAB>file<TAB>line                   its qualifying source of
#                                           jq-neutral.sh (N) or lib.sh (L)
# The allowlist arrives as JQN_ALLOW (file|function|shape lines). LC_ALL=C: BWK
# awk on macOS, mawk and gawk then all read bytes, the same way.
jqn_scan() {
  LC_ALL=C awk '
    function codectx(t) { return t == "C" || t == "P" || t == "B" }
    function initcode(l) {
      cur[l] = ""; inw[l] = 0; nw[l] = 0; w1[l] = ""; rt[l] = 0; arr[l] = 0
      pd[l] = 0; sb[l] = 0; cd[l] = 0; launch[l] = ""; lname[l] = ""
      lsub[l] = 0; srcp[l] = 0; lastsep[l] = "nl"; cmdsep[l] = "nl"; casen[l] = 0
      skipa[l] = 0; ar[l] = 0; pipesh[l] = ""; cw[l] = ""; pw[l] = ""; psep[l] = "nl"
      arc[l] = 0; ad[l] = 0; arx[l] = 0; timeopt[l] = 0; fexec[l] = 0; noarg[l] = 0
    }
    # Contexts: C the file, P $( ) <( ) >( ), B backticks, D double quotes,
    # S single quotes, A $-single quotes, V ${ }, H a here-document body.
    function push(t, o) { sp++; ctx[sp] = t; own[sp] = o; vd[sp] = 0; if (codectx(t)) initcode(sp) }
    function pop() { if (sp > 1) sp-- }
    # pushp: at "$(" (i on the "$"). "$((" opens an arithmetic expansion, whose
    # body is read as arithmetic up to its "))" and then the context closes;
    # anything else is a command substitution, read as commands to its ")".
    function pushp() {
      push("P", 0)
      if (substr(L, i + 2, 1) == "(") { ar[sp] = 1; arc[sp] = 1; ad[sp] = 0; arx[sp] = 1; i += 3 }
      else i += 2
    }
    # addc: the character joins the word its owning code context is building.
    function addc(c,   o) {
      if (codectx(ctx[sp])) { cur[sp] = cur[sp] c; inw[sp] = 1; return }
      o = own[sp]
      if (o > 0) { cur[o] = cur[o] c; inw[o] = 1 }
    }
    function refuse(shape, msg,   key) {
      if (shape == "command" && inl && inl == FNR) return
      key = FILENAME "|" fn "|" shape
      if (index(ALLOW, "\n" key "\n")) { print "A\t" FILENAME "\t" FNR "\t" shape "\t" fn; return }
      print "R\t" FILENAME "\t" FNR "\t" shape "\t" msg
    }
    function plainjq() { if (!firstjq) firstjq = FNR }
    # cmdword: v is in command-name position in context l.
    function cmdword(l, v,   b) {
      if (v == "jq") { plainjq(); return }
      if (v ~ /\/jq$/) { refuse("path", "runs the jq binary by its path (" v "), around the neutral jq"); return }
      b = v; sub(/.*\//, "", b)
      if (v == "command" || v == "builtin") { launch[l] = "command"; lname[l] = v; lsub[l] = 1; return }
      if (v == "exec") { launch[l] = "exec"; lname[l] = v; lsub[l] = 1; return }
      if (index(LAUNCHERS, " " b " ")) { launch[l] = "launcher"; lname[l] = b; return }
      if (index(SHELLS, " " b " ")) { launch[l] = "shell"; lname[l] = b; pipesh[l] = b; return }
      if (v == "unset") { launch[l] = "unset"; return }
      if (v == "." || v == "source") srcp[l] = 1
    }
    function cs(l) { return casen[l] ? cst[l, casen[l]] : 0 }
    # surely: the source of v runs whenever v exists. It is the first command
    # of its list, or the second after a test of exactly that file, which
    # itself is first: `[ -f v ] && . v` or `[ ! -f v ] || . v`.
    function first(s) { return s != "&&" && s != "||" && s != "|" }
    function surely(l, v) {
      if (first(cmdsep[l])) return 1
      if (!first(psep[l])) return 0
      if (cmdsep[l] == "&&" && (pw[l] == "[ -f " v " ]" || pw[l] == "test -f " v)) return 1
      if (cmdsep[l] == "||" && (pw[l] == "[ ! -f " v " ]" || pw[l] == "test ! -f " v)) return 1
      return 0
    }
    function endcmd(l, sep) {
      nw[l] = 0; w1[l] = ""; launch[l] = ""; lname[l] = ""; lsub[l] = 0; srcp[l] = 0
      rt[l] = 0; skipa[l] = 0; lastsep[l] = sep
      timeopt[l] = 0; fexec[l] = 0; noarg[l] = 0
      if (sep != "|") pipesh[l] = ""
      pw[l] = cw[l]; psep[l] = cmdsep[l]; cw[l] = ""; cmdsep[l] = sep
    }
    function opened(l) { cd[l]++; if (l == 1 && cd[1] == 1 && pfn != "") { fn = pfn; pfn = "" } }
    function closed(l) { if (cd[l] > 0) cd[l]--; if (l == 1 && cd[1] == 0) fn = "" }
    function trimmed(   t) { t = $0; sub(/^[ \t]+/, "", t); sub(/[ \t]+$/, "", t); return t }
    function fndef(l, v) {
      if (v == "jq") {
        # the ONE exception: the neutral definition itself, line for line, in a
        # file the inline list names (the fallback of a lib.sh), once
        if (index(INLINE, "\n" FILENAME "\n") && trimmed() == DEF && !ninl) { ninl++; inl = FNR }
        else refuse("fndef", "defines a function named jq, which replaces the neutral one")
      }
      if (l == 1 && cd[1] == 0) pfn = v
    }
    function endword(l,   v, k) {
      if (!inw[l]) return
      v = cur[l]; cur[l] = ""; inw[l] = 0
      if (arc[l] > 0) return
      if (rt[l]) { rt[l] = 0; return }
      cw[l] = (cw[l] == "") ? v : cw[l] " " v
      if (arr[l] > 0) return
      k = cs(l)
      if (k == 2) {
        # a case pattern: its words are patterns, never commands
        if (v == "esac") { casen[l]--; closed(l); nw[l] = 1; w1[l] = v }
        return
      }
      if (nw[l] == 0) {
        if (timeopt[l]) { if (v == "-p" || v == "--") return; timeopt[l] = 0 }
        if (v ~ /^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?[+]?=/) return
        if (v == "time") { timeopt[l] = 1; return }
        if (v == "then" || v == "do" || v == "else" || v == "elif" || v == "!") return
        if (v == "if" || v == "while" || v == "until" || v == "{") { opened(l); return }
        if (v == "}" || v == "fi" || v == "done") { closed(l); nw[l] = 1; w1[l] = v; return }
        if (v == "esac" && casen[l]) { casen[l]--; closed(l); nw[l] = 1; w1[l] = v; return }
        if (v == "case") { opened(l); casen[l]++; cst[l, casen[l]] = 1; nw[l] = 1; w1[l] = v; return }
        if (v == "for" || v == "select") { opened(l); nw[l] = 1; w1[l] = v; return }
        if (v == "function") { nw[l] = 1; w1[l] = v; fnext = 1; return }
        nw[l] = 1; w1[l] = v; cmdsep[l] = lastsep[l]
        cmdword(l, v)
        return
      }
      nw[l]++
      if (w1[l] == "case" && v == "in" && k == 1) { cst[l, casen[l]] = 2; nw[l] = 0; return }
      if (fnext) { fnext = 0; fndef(l, v); return }
      if (srcp[l] && nw[l] == 2) {
        srcp[l] = 0
        if (v ~ /(^|\/)(jq-neutral|lib)\.sh$/ && l == 1 && cd[1] == 0 && fn == "" && surely(l, v)) {
          if (!firstjq && !srcline) { srcline = FNR; srckind = (v ~ /jq-neutral\.sh$/) ? "N" : "L"; srcpath = v }
          else if (!latesrc) latesrc = FNR
        }
        return
      }
      if (lsub[l]) {
        if (skipa[l]) { skipa[l] = 0; return }
        if (v ~ /^-/) { if (launch[l] == "exec" && v == "-a") skipa[l] = 1; if (v ~ /[vV]/) lname[l] = lname[l] " " v; return }
        lsub[l] = 0
        if (v == "jq" || v ~ /\/jq$/) {
          if (lname[l] ~ / -/) refuse("command", "`" lname[l] " jq` answers for the neutral jq FUNCTION, not the binary: a presence check must be `type -P jq`")
          else refuse(launch[l], "`" lname[l] " jq` reaches the jq binary around the neutral jq")
          return
        }
        launch[l] = ""; lname[l] = ""
        cmdword(l, v)
        return
      }
      isjq = (v == "jq" || v ~ /\/jq$/)
      b = v; sub(/.*\//, "", b)
      if (launch[l] == "launcher") {
        if (v ~ /^-(exec|execdir|ok|okdir)$/) fexec[l] = 1
        if (isjq && lname[l] == "find" && !fexec[l]) return
        if (isjq && !noarg[l]) refuse("launcher", lname[l] " runs the jq binary, around the neutral jq (a function is not a program)")
        else if (index(SHELLS, " " v " ")) { launch[l] = "shell"; lname[l] = lname[l] " " v; pipesh[l] = v }
        else if (!isjq && v !~ /^-/ && index(NOARGRUN, " " b " ")) noarg[l] = 1
      }
      else if (launch[l] == "shell") { if (v ~ JQRE) refuse("shell", lname[l] " runs jq in a child shell, which does not inherit the neutral jq") }
      else if (launch[l] == "unset") { if (v == "jq") refuse("unset", "unsets the neutral jq") }
      else if (isjq) {
        # any other command: a jq in an ARGUMENT position may be run by it, and
        # what it runs is the binary, around the neutral function
        c1 = w1[l]; sub(/.*\//, "", c1)
        if (!index(NOARGRUN, " " c1 " ")) refuse("launcher", "`" c1 "` is given jq as an argument and may run it: the binary, around the neutral jq (a function is not a program)")
      }
    }
    function startfile() {
      curfile = FILENAME; sp = 1; ctx[1] = "C"; own[1] = 0; initcode(1)
      fn = ""; pfn = ""; fnext = 0; firstjq = 0; srcline = 0; srckind = ""; latesrc = 0
      nhq = 0; hqi = 0; ninl = 0; inl = 0; srcpath = ""
    }
    function ctxname(t) {
      if (t == "H") return "here-document"
      if (t == "P") return "$( ) or process substitution"
      if (t == "B") return "backtick substitution"
      if (t == "D") return "double-quoted string"
      if (t == "S" || t == "A") return "single-quoted string"
      if (t == "V") return "${ } expansion"
      return "context"
    }
    function endfile() {
      if (curfile == "") return
      if (firstjq) print "U\t" curfile "\t" firstjq
      if (srcline) print srckind "\t" curfile "\t" srcline "\t" srcpath
      if (ninl) print "I\t" curfile "\t" inl
      # a file the lexer cannot read to a clean end is not judged by it: refused,
      # whatever else it holds (an arithmetic command or here-document it
      # misread would otherwise swallow the rest of the file)
      if (sp > 1) print "R\t" curfile "\t" lastfnr "\tlexer\tends inside an unclosed " ctxname(ctx[sp]) " — the lexer lost sync, so nothing after the point where it did is judged"
      else if (arc[1] > 0) print "R\t" curfile "\t" lastfnr "\tlexer\tends inside an unclosed arithmetic command (( ... )) — the lexer lost sync"
      if (firstjq && !srcline) {
        if (latesrc) print "R\t" curfile "\t" firstjq "\tlate-source\truns jq at line " firstjq " but sources jq-neutral.sh (or lib.sh) only at line " latesrc ", after it"
        else print "R\t" curfile "\t" firstjq "\tno-source\truns jq (first at line " firstjq ") with no source of jq-neutral.sh or lib.sh before it that is sure to run (top level, outside any function or compound command, first in its list)"
      }
    }
    # heredoc: at "<<" (i on the first "<"); queues the body, returns the index
    # past the delimiter. An empty or numeric delimiter is a shift, not a body.
    function heredoc(l, L, i,   strip, q, d, c) {
      i += 2; strip = 0; q = 0; d = ""
      if (substr(L, i, 1) == "-") { strip = 1; i++ }
      while (substr(L, i, 1) == " " || substr(L, i, 1) == "\t") i++
      while (i <= length(L)) {
        c = substr(L, i, 1)
        if (c == " " || c == "\t" || c == "\n" || c == ";" || c == "|" || c == "&" || c == "<" || c == ">" || c == "(" || c == ")") break
        if (c == SQ || c == "\"" || c == "\\") { q = 1; i++; continue }
        d = d c; i++
      }
      if (d == "" || d ~ /^[0-9]+$/) return i
      nhq++; hqd[nhq] = d; hqs[nhq] = strip; hqq[nhq] = q
      hqsh[nhq] = (launch[l] == "shell") ? lname[l] : ""
      return i
    }
    function startbody() { if (hqi < nhq) { hqi++; push("H", -1); hcur[sp] = hqi } else { nhq = 0; hqi = 0 } }
    BEGIN {
      SQ = "\047"
      LAUNCHERS = " env xargs find timeout gtimeout nice nohup stdbuf time gtime sudo doas chroot ionice taskset setsid flock caffeinate unbuffer watch parallel strace ltrace chrt nocache script "
      SHELLS = " bash sh zsh dash ksh mksh eval su "
      # commands that do not run their arguments: a bare jq after them is data
      NOARGRUN = " type printf echo grep egrep fgrep rg [ [[ test for select which whereis hash chmod jq _fb_jq _rec_jq _hf_jq "
      JQRE = "(^|[^A-Za-z0-9_.-])jq([^A-Za-z0-9_.-]|$)"
      ALLOW = "\n" ENVIRON["JQN_ALLOW"] "\n"
      INLINE = "\n" ENVIRON["JQN_INLINE"] "\n"
      DEF = ENVIRON["JQN_DEF"]
    }
    FNR == 1 { endfile(); startfile() }
    {
      lastfnr = FNR
      L = $0 "\n"; n = length(L); i = 1
      if (ctx[sp] == "H") {
        h = hcur[sp]; t = $0
        if (hqs[h]) sub(/^\t+/, "", t)
        if (t == hqd[h]) { pop(); startbody(); next }
        if (hqsh[h] != "" && $0 ~ JQRE) refuse("shell", hqsh[h] " is fed jq through a here-document: a child shell does not inherit the neutral jq")
        if (hqq[h]) next
      }
      while (i <= n) {
        t = ctx[sp]; c = substr(L, i, 1)
        if (t == "S") {
          j = index(substr(L, i), SQ)
          if (!j) { addc(substr(L, i)); i = n + 1; continue }
          addc(substr(L, i, j - 1)); pop(); i += j; continue
        }
        if (t == "A") {
          if (c == "\\") { addc(substr(L, i + 1, 1)); i += 2; continue }
          if (c == SQ) { pop(); i++; continue }
          addc(c); i++; continue
        }
        if (t == "D") {
          if (c == "\\") {
            nc = substr(L, i + 1, 1)
            if (nc == "\"" || nc == "\\" || nc == "$" || nc == "`") { addc(nc); i += 2 }
            else if (nc == "\n") i += 2
            else { addc(c); i++ }
            continue
          }
          if (c == "\"") { pop(); i++; continue }
          if (c == "$" && substr(L, i + 1, 1) == "(") { addc("$"); pushp(); continue }
          if (c == "$" && substr(L, i + 1, 1) == "{") { addc("$"); push("V", -1); i += 2; continue }
          if (c == "`") { addc("$"); push("B", 0); i++; continue }
          addc(c); i++; continue
        }
        if (t == "V" || t == "H") {
          if (c == "\\") { i += 2; continue }
          if (c == "$" && substr(L, i + 1, 1) == "(") { pushp(); continue }
          if (c == "$" && substr(L, i + 1, 1) == "{") { push("V", -1); i += 2; continue }
          if (c == "`") { push("B", 0); i++; continue }
          if (t == "V") {
            if (c == "{") { vd[sp]++; i++; continue }
            if (c == "}") { if (vd[sp]) vd[sp]--; else pop(); i++; continue }
            if (c == "\"") { push("D", -1); i++; continue }
            if (c == SQ && codectx(ctx[sp - 1])) { push("S", -1); i++; continue }
          }
          i++; continue
        }
        # a code context
        l = sp
        if (arc[l] > 0) {
          # inside (( ... )): words are names, < > ; | & # are operators, and a
          # << is a shift, never a here-document. $(...), backticks and quotes
          # still open their contexts below, so a command in them is still seen.
          if (c == "(") { ad[l]++; i++; continue }
          if (c == ")") {
            if (ad[l] > 0) { ad[l]--; i++; continue }
            if (substr(L, i + 1, 1) == ")") {
              arc[l] = 0; cur[l] = ""; inw[l] = 0; i += 2
              if (arx[l]) { arx[l] = 0; pop() }
              continue
            }
            # "(( ... ) ...": bash falls back to nested subshells, which this
            # lexer does not follow
            refuse("lexer", "a (( ... ) ... construct bash reads as nested subshells — the lexer cannot follow it")
            arc[l] = 0; cur[l] = ""; inw[l] = 0; i++; continue
          }
          if (c == "<" || c == ">" || c == ";" || c == "|" || c == "&" || c == "#") { if (c != "#") { cur[l] = ""; inw[l] = 0 } i++; continue }
        }
        if (c == "(" && substr(L, i + 1, 1) == "(" && !inw[l] && cs(l) != 2 && arr[l] == 0 && (nw[l] == 0 || (nw[l] == 1 && w1[l] == "for"))) {
          # an arithmetic command, or the header of a C-style for
          if (nw[l] == 0) { nw[l] = 1; w1[l] = "(("; cmdsep[l] = lastsep[l] }
          arc[l] = 1; ad[l] = 0; i += 2; continue
        }
        if (match(substr(L, i), /^[A-Za-z0-9_.\/:=+,%@~^!*?{}-]+/)) { cur[l] = cur[l] substr(L, i, RLENGTH); inw[l] = 1; i += RLENGTH; continue }
        if (c == "\\") { nc = substr(L, i + 1, 1); if (nc != "\n") addc(nc); i += 2; continue }
        if (c == SQ) { inw[l] = 1; push("S", l); i++; continue }
        if (c == "\"") { inw[l] = 1; push("D", l); i++; continue }
        if (c == "$") {
          nc = substr(L, i + 1, 1)
          if (nc == "(") { addc("$"); pushp(); continue }
          if (nc == "{") { addc("$"); push("V", -1); i += 2; continue }
          if (nc == SQ) { inw[l] = 1; push("A", l); i += 2; continue }
          if (nc == "\"") { inw[l] = 1; push("D", l); i += 2; continue }
          addc("$"); i++; continue
        }
        if (c == "`") {
          if (t == "B") { endword(l); endcmd(l, "nl"); pop(); i++; continue }
          addc("$"); push("B", 0); i++; continue
        }
        if (c == "#" && !inw[l]) { i = n; continue }
        if (c == " " || c == "\t") { endword(l); i++; continue }
        if (c == "\n") {
          endword(l)
          # a here-document whose pipeline runs on into a shell feeds that shell
          if (pipesh[l] != "") for (k = hqi + 1; k <= nhq; k++) if (hqsh[k] == "") hqsh[k] = pipesh[l]
          if (cs(l) != 2) endcmd(l, "nl")
          i++; if (nhq > hqi) startbody(); continue
        }
        if (c == ";") {
          endword(l)
          nc = substr(L, i + 1, 1)
          if (nc == ";" || nc == "&") { if (casen[l]) cst[l, casen[l]] = 2; i++; if (substr(L, i + 1, 1) == "&") i++ }
          endcmd(l, ";"); i++; continue
        }
        if (c == "&") {
          endword(l); nc = substr(L, i + 1, 1)
          if (nc == "&") { endcmd(l, "&&"); i += 2; continue }
          if (nc == ">") { rt[l] = 1; i += 2; if (substr(L, i, 1) == ">") i++; continue }
          endcmd(l, "&"); i++; continue
        }
        if (c == "|") {
          endword(l)
          if (cs(l) == 2) { i++; continue }
          nc = substr(L, i + 1, 1)
          if (nc == "|") { endcmd(l, "||"); i += 2; continue }
          endcmd(l, "|"); i++; if (nc == "&") i++
          continue
        }
        if (c == "<" || c == ">") {
          if (inw[l] && cur[l] ~ /^[0-9]+$/) { cur[l] = ""; inw[l] = 0 } else endword(l)
          nc = substr(L, i + 1, 1)
          if (nc == "(") { inw[l] = 1; addc("$"); push("P", 0); i += 2; continue }
          if (c == "<" && nc == "<" && substr(L, i + 2, 1) == "<") { rt[l] = 1; i += 3; continue }
          if (c == "<" && nc == "<" && ar[l]) { i += 2; continue }
          if (c == "<" && nc == "<") { i = heredoc(l, L, i); continue }
          i++
          if (nc == ">" || nc == "|" || nc == "&" || (c == "<" && nc == ">")) i++
          rt[l] = 1; continue
        }
        if (c == "(") {
          if (inw[l] && cur[l] ~ /=$/) { cur[l] = ""; inw[l] = 0; arr[l]++; i++; continue }
          r = substr(L, i + 1); sub(/^[ \t]*/, "", r)
          if (inw[l] && nw[l] == 0 && cs(l) != 2 && substr(r, 1, 1) == ")") {
            v = cur[l]; cur[l] = ""; inw[l] = 0; fndef(l, v)
            i = index(substr(L, i), ")") + i; endcmd(l, "nl"); continue
          }
          endword(l)
          if (cs(l) == 2) { i++; continue }
          if (nw[l] == 1 && substr(r, 1, 1) == ")") {
            fndef(l, w1[l]); i = index(substr(L, i), ")") + i; endcmd(l, "nl"); continue
          }
          if (nw[l] == 0) { sb[l]++; opened(l) } else pd[l]++
          i++; continue
        }
        if (c == ")") {
          endword(l)
          if (cs(l) == 2) { cst[l, casen[l]] = 3; endcmd(l, "nl"); i++; continue }
          if (arr[l] > 0) { arr[l]--; i++; continue }
          if (sb[l] > 0) { sb[l]--; closed(l); i++; continue }
          if (pd[l] > 0) { pd[l]--; i++; continue }
          if (t == "P") { endcmd(l, "nl"); pop(); i++; continue }
          i++; continue
        }
        addc(c); i++
      }
    }
    END { endfile() }
  ' "$@"
}

# jqn_resolve <scanned file> <lexed sourced path> — the path a source line names,
# normalized, as the scan sees it: a leading $VAR, ${VAR} or $(...) (lexed to
# "$" and the variable's name) is taken to be the scanned file's own directory,
# the way every hook and script of this tree spells it; a relative path is
# relative to that directory too. The result has no "." or ".." segment, so a
# path that climbs out of the directory (`$d/../boards/lib.sh`) names the file it
# reaches, not the one beside the scanned file.
jqn_resolve() {
  local f="$1" p="$2" d
  case "$f" in */*) d="${f%/*}" ;; *) d=. ;; esac
  case "$p" in
    /*) ;;
    '$'*)
      p="${p#'$'}"
      while [ -n "$p" ]; do
        case "${p:0:1}" in [A-Za-z0-9_]) p="${p:1}" ;; *) break ;; esac
      done
      p="$d/$p" ;;
    *) p="$d/$p" ;;
  esac
  jqn_norm "$p"
}

# jqn_norm <path> — the path with no "//", "." or ".." segment (textually; a
# relative path stays relative, ".." above its start is kept).
jqn_norm() {
  local p="$1" abs="" seg out="" i n=0 parts=() IFS=/
  case "$p" in /*) abs=/ ;; esac
  set -f
  for seg in $p; do
    case "$seg" in
      ""|.) ;;
      ..) if [ "$n" -gt 0 ] && [ "${parts[n-1]}" != .. ]; then n=$((n - 1)); elif [ -z "$abs" ]; then parts[n]=..; n=$((n + 1)); fi ;;
      *) parts[n]="$seg"; n=$((n + 1)) ;;
    esac
  done
  set +f
  for ((i = 0; i < n; i++)); do out="$out${out:+/}${parts[i]}"; done
  printf '%s%s' "$abs" "$out"
}

# jqn_check <file>... — THE verdict, used by the real scan below AND by every
# negative control (the AB#535 lesson: a control that retypes the check can stay
# green after it regresses). Prints a FAIL: line per refusal, an ok: line per
# allowlisted use; returns 1 on any refusal. JQN_ALLOWLIST is the allowlist.
jqn_check() {
  local out rc=0 kind f line shape why lib fnname tab=$'\t' nl=$'\n' nset=$'\n'
  for f in "$@"; do
    # awk reads a directory or an unreadable path as an empty file: never a pass
    if [ ! -f "$f" ] || [ ! -r "$f" ]; then echo "FAIL: $f: [unreadable] is not a readable file — not scanned"; rc=1; fi
  done
  [ "$rc" -eq 0 ] || return 1
  out="$(JQN_ALLOW="$JQN_ALLOWLIST" JQN_INLINE="$JQN_INLINE" JQN_DEF="$JQN_DEFINITION" jqn_scan "$@")" || { echo "FAIL: the jq scan itself failed"; return 1; }
  # the files that source jq-neutral.sh themselves
  while IFS="$tab" read -r kind f line shape why; do
    [ "$kind" = N ] && nset="$nset$(jqn_norm "$f")$nl"
  done <<<"$out"
  while IFS="$tab" read -r kind f line shape why; do
    case "$kind" in
      R) echo "FAIL: $f:$line: [$shape] $why"; rc=1 ;;
      A) echo "ok:   $f:$line: [$shape] allowlisted by name ($why)" ;;
      I) echo "ok:   $f:$line: [fndef] the neutral definition, inline, as the fallback of a missing jq-neutral.sh (exact allowlist entry)" ;;
      L)
        # Only a file that runs jq leans on a lib.sh: the one its source line
        # NAMES, resolved (jqn_resolve), which must be a scanned file that
        # sources jq-neutral.sh itself. $shape holds the lexed path.
        case "$nl$out" in *"${nl}U$tab$f$tab"*) ;; *) continue ;; esac
        lib="$(jqn_resolve "$f" "$shape")"
        case "$nset" in
          *"$nl$lib$nl"*) ;;
          *) echo "FAIL: $f:$line: [lib] reaches jq-neutral.sh only through $lib (the lib.sh its source line names), which is not a scanned file that sources jq-neutral.sh itself"; rc=1 ;;
        esac
        ;;
    esac
  done <<<"$out"
  # Two-sided: an inline entry for a file scanned here must match exactly one
  # definition line in it, and an allowlist entry that matches no use is stale.
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    case " $* " in *" $f "*) ;; *) continue ;; esac
    case "$nl$out" in
      *"${nl}I$tab$f$tab"*) ;;
      *) echo "FAIL: inline entry '$f' matches no line of exactly: $JQN_DEFINITION — delete it, or restore the fallback"; rc=1 ;;
    esac
  done <<<"$JQN_INLINE"
  while IFS='|' read -r f fnname shape; do
    [ -n "$f" ] || continue
    case " $* " in *" $f "*) ;; *) continue ;; esac
    case "$nl$out" in
      *"${nl}A$tab$f$tab"*"$tab$shape$tab$fnname$nl"*|*"${nl}A$tab$f$tab"*"$tab$shape$tab$fnname") ;;
      *) echo "FAIL: allowlist entry '$f|$fnname|$shape' matches no use in $f — delete it"; rc=1 ;;
    esac
  done <<<"$JQN_ALLOWLIST"
  return "$rc"
}

# jqn_copies <original> <file>... — every copy byte-equal to the original, and
# the original defines the neutral jq exactly. The same function the copy
# control below calls.
jqn_copies() {
  local orig="$1" f rc=0
  shift
  if [ ! -f "$orig" ]; then
    echo "FAIL: $orig is missing — nothing defines the neutral jq"
    return 1
  fi
  # exactly: its comments and blank lines aside, the ONE definition line. A
  # file that also redefines jq, unsets it or defines another function would
  # reach every jq (and, byte for byte, every copy of it).
  local line t n=0 bad=""
  while IFS= read -r line || [ -n "$line" ]; do
    t="${line#"${line%%[![:space:]]*}"}"
    case "$t" in ""|"#"*) continue ;; esac
    n=$((n + 1))
    [ "$line" = "$JQN_DEFINITION" ] || bad="$line"
  done <"$orig"
  if [ "$n" -ne 1 ] || [ -n "$bad" ]; then
    echo "FAIL: $orig must hold exactly one line besides comments and blanks — $JQN_DEFINITION — and holds $n${bad:+ (one is: $bad)}"
    rc=1
  fi
  for f in "$@"; do
    if [ ! -f "$f" ]; then
      echo "FAIL: $f is missing — the unit beside it cannot reach $orig by its own path"
      rc=1
    elif ! cmp -s -- "$orig" "$f"; then
      echo "FAIL: $f is not byte-equal to $orig — every copy is the original, verbatim"
      rc=1
    fi
  done
  return "$rc"
}

# The copies: the declared ones, and any other jq-neutral.sh in the tree.
jqn_copy_list=()
for f in $JQN_COPIES; do jqn_copy_list+=("$f"); done
while IFS= read -r -d '' f; do
  f="${f#./}"
  case " $JQN_COPIES $JQN_ORIGINAL " in *" $f "*) continue ;; esac
  jqn_copy_list+=("$f")
done < <(find scripts home -name 'jq-neutral.sh' -print0 2>/dev/null)
if jqn_out="$(jqn_copies "$JQN_ORIGINAL" ${jqn_copy_list[@]+"${jqn_copy_list[@]}"})"; then
  echo "ok:   $JQN_ORIGINAL defines the neutral jq, and its ${#jqn_copy_list[@]} copies are byte-equal to it"
else
  printf '%s\n' "$jqn_out"
  fail=1
fi

# The scan: every *.sh under scripts/, home/hooks/ and home/skills/, except the
# copies of the neutral file (held equal above).
jqn_files=()
while IFS= read -r -d '' f; do
  jqn_files+=("${f#./}")
done < <(find scripts home/hooks home/skills -name '*.sh' ! -name 'jq-neutral.sh' -print0 2>/dev/null | LC_ALL=C sort -z)
if [ "${#jqn_files[@]}" -eq 0 ]; then
  echo "FAIL: no shell file found under scripts/, home/hooks/ or home/skills/ — nothing was scanned"
  fail=1
elif jqn_out="$(jqn_check "${jqn_files[@]}")"; then
  [ -z "$jqn_out" ] || printf '%s\n' "$jqn_out"
  echo "ok:   every jq in the ${#jqn_files[@]} shell files under scripts/, home/hooks/ and home/skills/ runs HOME-neutral"
else
  printf '%s\n' "$jqn_out"
  fail=1
fi

# Negative controls (REQ-543): one fixture per refused shape, each refused by
# jqn_check — the function the scan above calls — for its stated reason; a
# decoy file of everything the scan must NOT judge passes; and a copy that
# differs is refused by jqn_copies. Fixtures live in an isolated mktemp dir.
jqn_dir="$(mktemp -d "${TMPDIR:-/tmp}/validate-config-jqn.XXXXXX")"
jqn_ctl_ok=1
# jqn_control <shape> <description> <fixture>... — the fixtures must be refused
# as [<shape>].
jqn_control() {
  local want="$1" desc="$2" out
  shift 2
  if out="$(jqn_check "$@")"; then
    echo "FAIL: negative control — the jq scan accepted the $desc fixture; it must be refused as [$want]"
    jqn_ctl_ok=0; fail=1
  elif [[ "$out" == *"[$want]"* ]]; then
    echo "ok:   negative control — the jq scan refuses the $desc fixture as [$want]"
  else
    echo "FAIL: negative control — the jq scan refused the $desc fixture, but not as [$want]:"
    printf '%s\n' "$out" | sed 's/^/      /'
    jqn_ctl_ok=0; fail=1
  fi
}
# jqn_fixture <name> — stdin becomes the fixture file <name> in the control dir.
jqn_fixture() {
  case "$1" in */*) mkdir -p "$jqn_dir/${1%/*}" || return 1 ;; esac
  cat >"$jqn_dir/$1"
}

jqn_fixture command.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
x="$(printf 1 | command jq .)"
JQNFIX
jqn_fixture presence.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
command -v jq >/dev/null || exit 1
JQNFIX
jqn_fixture exec.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
f() { ( cd /; exec jq -n 1 ); }
JQNFIX
jqn_fixture path.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
v="$("$bin"/jq -n 1)"
JQNFIX
jqn_fixture env.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
env HOME="$h" jq -n 1
JQNFIX
jqn_fixture xargs.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
printf '%s\n' a b | xargs -n1 jq -n
JQNFIX
jqn_fixture find.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
find . -name '*.json' -exec jq . {} \;
JQNFIX
jqn_fixture timeout.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
if timeout 5 jq -n 1 >/dev/null; then :; fi
JQNFIX
jqn_fixture bash-c.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
bash -c 'jq -n 1'
JQNFIX
jqn_fixture sh-c.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
out="$(sh -c "printf 1 | jq .")"
JQNFIX
jqn_fixture xargs-sh.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
find . -name '*.json' -print0 | xargs -0 -I{} sh -c 'jq . "$1"' _ {}
JQNFIX
jqn_fixture heredoc-shell.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
bash -s <<'EOF'
printf 1 | jq .
EOF
JQNFIX
jqn_fixture heredoc-pipe.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
cat <<EOF | sh
jq -n 1
EOF
JQNFIX
jqn_fixture fndef.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
jq() { HOME="$h" "$bin" "$@"; }
JQNFIX
jqn_fixture unset.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
unset -f jq
JQNFIX
jqn_fixture no-source.sh <<'JQNFIX'
#!/usr/bin/env bash
v="$(jq -n 1)"
JQNFIX
jqn_fixture late-source.sh <<'JQNFIX'
v="$(jq -n 1)"
. "$d/jq-neutral.sh"
JQNFIX
jqn_fixture cond-source.sh <<'JQNFIX'
[ -n "$want" ] && . "$d/jq-neutral.sh"
jq -n 1
JQNFIX
jqn_fixture other-guard.sh <<'JQNFIX'
[ ! -f "$d/other.sh" ] || . "$d/jq-neutral.sh"
jq -n 1
JQNFIX
jqn_fixture fn-source.sh <<'JQNFIX'
load() { . "$d/jq-neutral.sh"; }
load
jq -n 1
JQNFIX
jqn_fixture if-source.sh <<'JQNFIX'
if [ -f "$d/jq-neutral.sh" ]; then
  . "$d/jq-neutral.sh"
fi
jq -n 1
JQNFIX
jqn_fixture plainlib/lib.sh <<'JQNFIX'
helper() { :; }
JQNFIX
jqn_fixture plainlib/hook.sh <<'JQNFIX'
. "$HOOK_DIR/lib.sh"
jq -n 1
JQNFIX
jqn_fixture allowname.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
_fb_jq() { ( cd /; HOME=/ exec jq "$@" ); }
JQNFIX
# Round 2 (AB#1054): the lexer's own blind spots, and the launcher denylist.
jqn_fixture arith-shift.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
(( x << y ))
command jq -n 1
JQNFIX
jqn_fixture arith-shift-assign.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
(( n <<= 1 ))
bash -c 'jq -n 1'
JQNFIX
jqn_fixture for-arith.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
for ((i = 0; i << y; i++)); do :; done
env jq -n 1
JQNFIX
jqn_fixture heredoc-eof.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
cat <<EOF
the here-document is never closed
JQNFIX
jqn_fixture open-subst.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
x=$(echo hi
JQNFIX
jqn_fixture open-arith.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
(( x = 1
JQNFIX
jqn_fixture time-p.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
time -p command jq -n 1
JQNFIX
jqn_fixture time-dd.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
time -- command jq -n 1
JQNFIX
jqn_fixture libother/boards/lib.sh <<'JQNFIX'
helper() { :; }
JQNFIX
jqn_fixture libother/forge/lib.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
JQNFIX
jqn_fixture libother/forge/new.sh <<'JQNFIX'
. "$d/../boards/lib.sh"
jq -n 1
JQNFIX
jqn_fixture libother/forge/ok.sh <<'JQNFIX'
. "$d/lib.sh"
jq -n 1
JQNFIX
jqn_fixture sandbox-exec.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
sandbox-exec -p "$profile" jq -n 1
JQNFIX
jqn_fixture arch.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
arch -arm64 jq -n 1
JQNFIX
jqn_fixture ssh.sh <<'JQNFIX'
. "$d/jq-neutral.sh"
ssh host jq -n 1
JQNFIX
jqn_fixture arith-sync.sh <<'JQNFIX'
#!/usr/bin/env bash
(( n <<= 1 ))
for ((i = 0; i < 2; i++)); do :; done
m=$(( (n + 1) << 2 ))
jq -n 1
JQNFIX
jqn_fixture inline-ok.sh <<'JQNFIX'
[ -f "$d/jq-neutral.sh" ] || {
  jq() { HOME=/dev/null command jq "$@"; }
}
JQNFIX
jqn_fixture inline-variant.sh <<'JQNFIX'
[ -f "$d/jq-neutral.sh" ] || {
  jq() { command jq "$@"; }
}
JQNFIX
jqn_fixture inline-twice.sh <<'JQNFIX'
jq() { HOME=/dev/null command jq "$@"; }
jq() { HOME=/dev/null command jq "$@"; }
JQNFIX
# jqn_inline_control <accept|want-text> <desc> <inline-list> <fixture>... — the
# fixtures judged with JQN_INLINE set to the list: accepted, or refused with
# <want-text> in the verdict.
jqn_inline_control() {
  local want="$1" desc="$2" list="$3" out
  shift 3
  if out="$(JQN_INLINE="$list" jqn_check "$@")"; then
    if [ "$want" = accept ]; then echo "ok:   negative control — the jq scan accepts $desc"
    else echo "FAIL: negative control — the jq scan accepted $desc; it must be refused ($want)"; jqn_ctl_ok=0; fail=1; fi
  elif [ "$want" != accept ] && [[ "$out" == *"$want"* ]]; then
    echo "ok:   negative control — the jq scan refuses $desc ($want)"
  else
    echo "FAIL: negative control — the jq scan judged $desc wrongly (wanted: $want):"
    printf '%s\n' "$out" | sed 's/^/      /'
    jqn_ctl_ok=0; fail=1
  fi
}
jqn_control command "command jq" "$jqn_dir/command.sh"
jqn_control command "command -v jq presence check" "$jqn_dir/presence.sh"
jqn_control exec "exec jq" "$jqn_dir/exec.sh"
jqn_control path "path to jq" "$jqn_dir/path.sh"
jqn_control launcher "env launcher" "$jqn_dir/env.sh"
jqn_control launcher "xargs launcher" "$jqn_dir/xargs.sh"
jqn_control launcher "find -exec launcher" "$jqn_dir/find.sh"
jqn_control launcher "timeout launcher" "$jqn_dir/timeout.sh"
jqn_control shell "bash -c child shell" "$jqn_dir/bash-c.sh"
jqn_control shell "sh -c child shell" "$jqn_dir/sh-c.sh"
jqn_control shell "child shell under a launcher" "$jqn_dir/xargs-sh.sh"
jqn_control shell "here-document fed to a child shell" "$jqn_dir/heredoc-shell.sh"
jqn_control shell "here-document piped into a child shell" "$jqn_dir/heredoc-pipe.sh"
jqn_control fndef "function named jq" "$jqn_dir/fndef.sh"
jqn_control unset "unset -f jq" "$jqn_dir/unset.sh"
jqn_control no-source "missing source line" "$jqn_dir/no-source.sh"
jqn_control late-source "late source line" "$jqn_dir/late-source.sh"
jqn_control no-source "source after an unrelated &&" "$jqn_dir/cond-source.sh"
jqn_control no-source "source guarded by another file" "$jqn_dir/other-guard.sh"
jqn_control no-source "source inside a function" "$jqn_dir/fn-source.sh"
jqn_control no-source "source inside an if" "$jqn_dir/if-source.sh"
jqn_control lib "lib.sh that does not source jq-neutral.sh" "$jqn_dir/plainlib/lib.sh" "$jqn_dir/plainlib/hook.sh"
jqn_control exec "allowlisted function name in another file" "$jqn_dir/allowname.sh"
jqn_control command "(( x << y )) followed by command jq" "$jqn_dir/arith-shift.sh"
jqn_control shell "(( n <<= 1 )) followed by bash -c" "$jqn_dir/arith-shift-assign.sh"
jqn_control launcher "for (( ... << ... )) followed by env jq" "$jqn_dir/for-arith.sh"
jqn_control lexer "unterminated here-document" "$jqn_dir/heredoc-eof.sh"
jqn_control lexer "unterminated command substitution" "$jqn_dir/open-subst.sh"
jqn_control lexer "unterminated arithmetic command" "$jqn_dir/open-arith.sh"
jqn_control command "time -p command jq" "$jqn_dir/time-p.sh"
jqn_control command "time -- command jq" "$jqn_dir/time-dd.sh"
jqn_control lib "source of a lib.sh that is not the sibling" "$jqn_dir/libother/boards/lib.sh" "$jqn_dir/libother/forge/lib.sh" "$jqn_dir/libother/forge/new.sh"
jqn_control launcher "sandbox-exec in front of jq" "$jqn_dir/sandbox-exec.sh"
jqn_control launcher "arch in front of jq" "$jqn_dir/arch.sh"
jqn_control launcher "ssh in front of jq" "$jqn_dir/ssh.sh"
# the sibling lib.sh, named as such, is accepted: the lib check resolves the path
if jqn_out="$(jqn_check "$jqn_dir/libother/forge/lib.sh" "$jqn_dir/libother/forge/ok.sh")"; then
  echo "ok:   negative control — the jq scan accepts a source of the sibling lib.sh that itself sources jq-neutral.sh"
else
  echo "FAIL: negative control — the jq scan refused a source of the sibling lib.sh (a false positive):"
  printf '%s\n' "$jqn_out" | sed 's/^/      /'
  jqn_ctl_ok=0; fail=1
fi
# the lexer stays in sync past (( x << y )), (( n <<= 1 )), for (( ... )) and
# $(( ... << ... )): the jq after them is judged
if jqn_dec_out="$(jqn_check "$jqn_dir/arith-sync.sh")"; then
  echo "FAIL: negative control — the jq scan accepted an unsourced jq after arithmetic commands: it lost sync at a (( ... ))"
  jqn_ctl_ok=0; fail=1
elif [[ "$jqn_dec_out" == *"arith-sync.sh:5: [no-source]"* ]]; then
  echo "ok:   negative control — the jq scan reads arithmetic commands and expansions (with << shifts) as arithmetic and refuses the unsourced jq after them, on line 5"
else
  echo "FAIL: negative control — the jq scan refused the arithmetic fixture, but not at its jq call (line 5):"
  printf '%s\n' "$jqn_dec_out" | sed 's/^/      /'
  jqn_ctl_ok=0; fail=1
fi
# the inline definition: exact, once, in a listed file only; an entry needs its line
jqn_inline_control "[fndef]" "the neutral definition inline in a file no inline entry names" "" "$jqn_dir/inline-ok.sh"
jqn_inline_control accept "the neutral definition inline, exactly, in a file an inline entry names" "$jqn_dir/inline-ok.sh" "$jqn_dir/inline-ok.sh"
jqn_inline_control "[fndef]" "a variant of the inline definition in a file an inline entry names" "$jqn_dir/inline-variant.sh" "$jqn_dir/inline-variant.sh"
jqn_inline_control "[fndef]" "the inline definition twice in one file" "$jqn_dir/inline-twice.sh" "$jqn_dir/inline-twice.sh"
jqn_inline_control "inline entry" "an inline entry for a file that holds no such line" "$jqn_dir/time-p.sh" "$jqn_dir/time-p.sh"

# The decoy: every place a jq is NOT a command the scan must leave alone, and
# every accepted spelling of a real call after a sure source.
jqn_fixture decoy.sh <<'JQNFIX'
#!/usr/bin/env bash
# command jq, exec jq, env jq, /usr/bin/jq and bash -c 'jq' in a comment
set -euo pipefail
[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/jq-neutral.sh" ] \
  || . "$(dirname -- "${BASH_SOURCE[0]}")/jq-neutral.sh"
type -P jq >/dev/null 2>&1 || { echo "jq is not on PATH; command jq would fail" >&2; exit 1; }
msg='exec jq and xargs jq are refused'
x="$(printf '{"a":1}' | jq -r '.a | tostring | test("jq")')"
y=$(echo "${x#jq}" | "jq" .)
cat <<'EOF'
  command jq -n 1
  bash -c 'jq -n 1'
EOF
cat <<EOF
  env jq is only text here, $(printf 1 | jq .) is a call
EOF
case "$x" in
  jq|*/jq) echo "a pattern, not a command" ;;
esac
n=$(( 1 << 2 ))
v=(jq -n)
if jq -e . <<<"$x" >/dev/null; then :; fi
(( n <<= 1 ))
(( x = n << 2, n++ ))
for ((i = 0; i < 2; i++)); do (( n += i << 1 )); done
if (( n << 1 > 4 )); then :; fi
m=$(( (n + 1) << 2 ))
printf '%s\n' "$msg $y $n $m ${v[0]}" | jq -R .
JQNFIX
if jqn_dec_out="$(jqn_check "$jqn_dir/decoy.sh")"; then
  echo "ok:   negative control — the jq scan accepts a decoy of comments, strings, here-documents, case patterns, arithmetic shifts and sure-sourced calls"
else
  echo "FAIL: negative control — the jq scan refused a decoy that runs every jq through the neutral one (a false positive):"
  printf '%s\n' "$jqn_dec_out" | sed 's/^/      /'
  jqn_ctl_ok=0; fail=1
fi
# ...and not because it saw no call: without its source line, the same decoy is
# refused at line 6, its first real jq (lines 2, 5 and 6 before it only MENTION
# jq, in a comment and in strings).
grep -v 'jq-neutral' "$jqn_dir/decoy.sh" >"$jqn_dir/decoy-unsourced.sh"
if jqn_dec_out="$(jqn_check "$jqn_dir/decoy-unsourced.sh")"; then
  echo "FAIL: negative control — the jq scan accepted the decoy with its source line removed: it sees none of the decoy's jq calls"
  jqn_ctl_ok=0; fail=1
elif [[ "$jqn_dec_out" == *"decoy-unsourced.sh:6: [no-source]"* ]]; then
  echo "ok:   negative control — the jq scan refuses the unsourced decoy at its first real jq call (line 6), not at a mention"
else
  echo "FAIL: negative control — the jq scan refused the unsourced decoy, but not at its first real jq call (line 6):"
  printf '%s\n' "$jqn_dec_out" | sed 's/^/      /'
  jqn_ctl_ok=0; fail=1
fi
printf '%s\n' "$JQN_DEFINITION" >"$jqn_dir/original.sh"
printf '%s\n' 'jq() { command jq "$@"; }' >"$jqn_dir/copy.sh"
if jqn_copies "$jqn_dir/original.sh" "$jqn_dir/copy.sh" >/dev/null; then
  echo "FAIL: negative control — jqn_copies accepted a copy that differs from the original"
  jqn_ctl_ok=0; fail=1
elif jqn_copies "$jqn_dir/original.sh" "$jqn_dir/original.sh" >/dev/null; then
  echo "ok:   negative control — jqn_copies refuses a copy that is not byte-equal to the original and accepts one that is"
else
  echo "FAIL: negative control — jqn_copies refused a byte-equal copy"
  jqn_ctl_ok=0; fail=1
fi
# the original must hold exactly the one definition: an extra redefinition, or an
# unset, is refused, and (the copy being byte-equal) in every copy
printf '%s\n%s\n' "$JQN_DEFINITION" 'jq() { command jq "$@"; }' >"$jqn_dir/original-extra.sh"
printf '%s\n%s\n' "$JQN_DEFINITION" 'unset -f jq' >"$jqn_dir/original-unset.sh"
printf '%s\n%s\n%s\n\n' '#!/usr/bin/env bash' '# a comment' "$JQN_DEFINITION" >"$jqn_dir/original-comments.sh"
if jqn_copies "$jqn_dir/original-extra.sh" "$jqn_dir/original-extra.sh" >/dev/null \
   || jqn_copies "$jqn_dir/original-unset.sh" "$jqn_dir/original-unset.sh" >/dev/null; then
  echo "FAIL: negative control — jqn_copies accepted an original that holds more than the one neutral definition"
  jqn_ctl_ok=0; fail=1
elif ! jqn_copies "$jqn_dir/original-comments.sh" "$jqn_dir/original-comments.sh" >/dev/null; then
  echo "FAIL: negative control — jqn_copies refused an original of the definition, comments and blank lines"
  jqn_ctl_ok=0; fail=1
else
  echo "ok:   negative control — jqn_copies refuses an original (and so its copies) that holds more than the one definition line, and accepts one with only comments and blanks besides"
fi
if [ "$jqn_ctl_ok" -eq 1 ]; then
  echo "ok:   negative control — every refused-shape fixture of the jq HOME-neutral scan was refused for its stated reason"
else
  echo "FAIL: negative control — a fixture of the jq HOME-neutral scan was not judged as stated; the scan above cannot be trusted"
fi
rm -rf "$jqn_dir"

# =============================================================================
# Shipped scripts parse under /bin/bash (AB#518 round 2; scripts/drain/ added by AB#529)
# =============================================================================
#
# AB#518's second review round shipped a fix whose own follow-up commit broke
# bash 3.2 parsing: an apostrophe inside a `#` comment, sitting inside a
# $(...) command substitution, desyncs bash 3.2's lexer — it opens what the
# 3.2 parser reads as an unterminated string, paren-matching drifts, and the
# reported syntax error lands many lines away from the real defect (this
# repo's case: the possessive was in record_verification(), the error
# surfaced in _adapter_link_items()). `shellcheck` does not catch this (it
# parses with its own bash-5-class grammar) and neither does CI (Ubuntu ships
# bash 5 as /bin/bash) — bats and shellcheck were all green while the file
# would not even source on a real macOS shell. `bash -n` against whatever
# `bash` resolves to on PATH (the hooks check above) doesn't catch it either
# for the same reason if a Homebrew bash 5+ sits ahead of /bin/bash on PATH.
# The only thing that reproduces it is asking /bin/bash itself — the actual
# interpreter macOS runs when nothing overrides PATH — to parse the file.
echo "== Shipped scripts parse under the local /bin/bash (bash-3.2 class gate) =="
bash32_parse=0
if [ -x /bin/bash ]; then
  while IFS= read -r -d '' f; do
    if ! bash32_err="$(/bin/bash -n "$f" 2>&1)"; then
      echo "FAIL: $f does not parse under /bin/bash:"
      printf '%s\n' "$bash32_err" | sed 's/^/      /'
      bash32_parse=1
    fi
  # scripts/drain/ joined this list with AB#529: its helpers run in the same
  # place the adapters do — an operator's machine, where /bin/bash is 3.2 — so
  # leaving them out meant the one gate that can catch a bash-4-ism locally did
  # not look at them.
  done < <(find scripts/boards scripts/forge scripts/drain -maxdepth 1 -name '*.sh' -print0)
  if [ "$bash32_parse" -eq 0 ]; then
    echo "ok:   every scripts/boards/*.sh, scripts/forge/*.sh and scripts/drain/*.sh file parses under /bin/bash"
  else
    fail=1
  fi

  # Negative control: prove this gate actually catches the defect class it
  # claims to, rather than passing vacuously on every machine. An apostrophe
  # inside a `#` comment inside a $(...) substitution is exactly AB#518's
  # shape. This is only a meaningful assertion where /bin/bash really is
  # 3.x (macOS) — on Linux, /bin/bash is bash 5+ and the construct is valid
  # there, so asserting rejection would itself be a false test; note and
  # skip instead of faking a result.
  if /bin/bash --version 2>/dev/null | head -1 | grep -qE 'version 3\.'; then
    neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-neg-fixture.XXXXXX")"
    cat >"$neg_fixture" <<'FIXTURE'
#!/usr/bin/env bash
foo() {
  local x
  x="$(echo hi
    # a comment with an apostrophe's mark, inside a command substitution
    echo bye)"
}
FIXTURE
    if /bin/bash -n "$neg_fixture" 2>/dev/null; then
      echo "FAIL: negative control — /bin/bash accepted an apostrophe-in-comment-inside-\$(...) fixture; the bash-3.2 parse gate above cannot be trusted to catch AB#518's defect class on this machine"
      fail=1
    else
      echo "ok:   negative control — /bin/bash (3.x) rejects an apostrophe-in-comment-inside-\$(...) fixture, confirming the gate above has teeth here"
    fi
    rm -f "$neg_fixture"
  else
    bash32_ver="$(/bin/bash --version 2>/dev/null | head -1)"
    echo "note: /bin/bash here is not 3.x ($bash32_ver) — the parse gate above is real but degrades to a no-op for this specific defect class on this machine; CI (Ubuntu, bash 5) cannot catch it either. Run this locally on macOS before committing to scripts/boards/, scripts/forge/ or scripts/drain/."
  fi
else
  echo "note: /bin/bash not found on this machine — the bash-3.2 parse gate is skipped (has no teeth here regardless)"
fi

# =============================================================================
# Board port contract (AB#514 — REQ-509, REQ-510, REQ-524)
# =============================================================================
#
# Self-contained section: everything below reads scripts/boards/contract.sh and
# touches no variable defined above except $fail. The conformance suite proves
# the adapters BEHAVE; these are the static properties a behavioural suite
# cannot see — that the contract document, the dispatcher, the adapters, the
# process profiles and the setup definitions all still describe the same port.
# Each one has a decay mode that has already happened somewhere in this repo:
# a document that stops matching the code, a platform added with half its
# supporting files, a caller reaching a vendor API directly.

echo "== Board port: contract document =="
if [ ! -f scripts/boards/contract.sh ]; then
  echo "FAIL: scripts/boards/contract.sh not found — the contract cannot be parsed"
  fail=1
else
  # shellcheck source=/dev/null
  source scripts/boards/contract.sh

  contract_version="$(board_contract_version 2>&1)"
  if printf '%s' "$contract_version" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
    echo "ok:   docs/board-port.md declares contract version $contract_version"
  else
    echo "FAIL: docs/board-port.md declares no parseable contract version"
    echo "      a contract with no version cannot be changed visibly: $contract_version"
    fail=1
  fi

  # REQ-524 static hook: the contract must carry an authority section, or the
  # adapter declarations below are obligations with nothing to point at.
  if grep -qE '^## Authority' docs/board-port.md &&
     grep -qi 'never from stored credentials\|coordinates, never credentials' docs/board-port.md; then
    echo "ok:   docs/board-port.md carries an authority section"
  else
    echo "FAIL: docs/board-port.md has no authority section (REQ-524 requires one)"
    fail=1
  fi

  # shellcheck disable=SC2016  # the backticks are markdown in the grep pattern, not substitution
  if grep -qiE 'exit 2|`2`' docs/board-port.md && grep -qi 'UNSUPPORTED' docs/board-port.md; then
    echo "ok:   docs/board-port.md reserves an outcome for 'not supported on this platform'"
  else
    echo "FAIL: docs/board-port.md does not reserve an outcome for 'not supported on this platform'"
    fail=1
  fi

  # The deviation register is human and CI documentation, not a runtime gate —
  # no production caller consults it to decide whether to proceed (that used
  # to be scripts/detect-candidates.sh's job; it now checks the adapter's
  # actual exit code at each call site instead, precisely because coupling a
  # caller's fail-closed behaviour to this table was the AB#526 trust defect:
  # fixing a registered adapter bug silently deleted its row and disabled the
  # guard for every platform, unnoticed). Gated here on parseability, not
  # content, same as every other enumeration in this section: a broken anchor
  # is a CI failure, not a silently empty table.
  dev_rows="$(board_deviation_rows 2>&1)" || dev_rows=""
  dev_row_count="$(printf '%s\n' "$dev_rows" | grep -c '^|' || true)"
  if [ "$dev_row_count" -lt 1 ]; then
    echo "FAIL: the known-deviations register parsed to $dev_row_count rows"
    echo "      This register is documentation of tracked defects, not a runtime gate;"
    echo "      an unparseable one loses that documentation silently rather than failing."
    fail=1
  else
    echo "ok:   the known-deviations register parses ($dev_row_count rows)"
  fi

  echo "== Board port: document, dispatcher and adapters agree on the operation set =="
  OPERATION_FLOOR=10
  doc_ops="$(board_contract_operations 2>&1 | LC_ALL=C sort)" || doc_ops=""
  port_ops="$(board_port_public_operations 2>&1 | LC_ALL=C sort)" || port_ops=""
  # A parse failure prints a diagnostic instead of operations, so require the
  # result to LOOK like an operation set rather than merely to be non-empty.
  doc_ops="$(printf '%s\n' "$doc_ops" | grep -E '^[a-z_]+$' || true)"
  port_ops="$(printf '%s\n' "$port_ops" | grep -E '^[a-z_]+$' || true)"
  doc_op_count="$(printf '%s\n' "$doc_ops" | grep -c . || true)"
  if [ -z "$doc_ops" ] || [ -z "$port_ops" ] || [ "$doc_op_count" -lt "$OPERATION_FLOOR" ]; then
    echo "FAIL: could not enumerate the operation set (parsed $doc_op_count from the contract, floor $OPERATION_FLOOR)"
    echo "      An unparseable contract must fail this gate, not skip it: every check"
    echo "      below iterates the operation set, and an empty set passes them all."
    fail=1
    doc_ops=""
  elif [ "$doc_ops" = "$port_ops" ]; then
    echo "ok:   docs/board-port.md and port.sh declare the same $(printf '%s\n' "$doc_ops" | wc -l | tr -d ' ') operations"
  else
    echo "FAIL: the contract document and port.sh disagree on the operation set:"
    diff <(printf '%s\n' "$doc_ops") <(printf '%s\n' "$port_ops") | sed 's/^/      /'
    echo "      (< only in docs/board-port.md, > only in port.sh)"
    fail=1
  fi

  # Every operation the document declares must have its own section. A row with
  # no section is a name with no declared semantics, which is how two adapters
  # end up implementing it differently.
  op_sections=0
  op_checked=0
  for op in $doc_ops; do
    op_checked=$((op_checked + 1))
    if ! grep -qE "^### \`?${op}\`?$" docs/board-port.md; then
      echo "FAIL: operation '$op' is in the contract's table but has no '### $op' section"
      op_sections=1
    fi
  done
  # Do not report success for a loop that ran zero times — that is the same
  # false green the enumeration floor above exists to stop.
  if [ "$op_checked" -eq 0 ]; then
    echo "FAIL: no operations to check for their own section (the operation set is empty)"
    fail=1
  elif [ "$op_sections" -eq 0 ]; then
    echo "ok:   every declared operation ($op_checked) has its own section"
  else
    fail=1
  fi

  # Every check in this section is a LOOP over a discovered set, so an
  # enumeration that comes back empty does not fail — it passes, having checked
  # nothing. That is the failure mode this whole section exists to prevent, so
  # each enumeration is captured, tested for emptiness, and floored. Renaming a
  # doc anchor or deleting one @port-adapter marker must turn the gate red, not
  # quiet. Lowering a floor is how you decommission something, deliberately.
  ADAPTER_FLOOR=3
  PLATFORM_FLOOR=3

  echo "== Board port: adapter declarations =="
  adapters="$(board_adapter_files 2>&1)" || adapters=""
  adapter_count="$(printf '%s\n' "$adapters" | grep -c '\.sh$' || true)"
  if [ -z "$adapters" ] || [ "$adapter_count" -lt "$ADAPTER_FLOOR" ]; then
    echo "FAIL: discovered $adapter_count board adapters, expected at least $ADAPTER_FLOOR"
    echo "      Adapters are found by their '# @port-adapter:' marker. A missing marker"
    echo "      removes that adapter from EVERY check below without failing any of them."
    fail=1
    adapters=""
  else
    echo "ok:   discovered $adapter_count board adapters by their @port-adapter marker"
  fi
  contract_major="${contract_version%%.*}"
  # legacy-exit2 collapses FAILED onto the exit code reserved for UNSUPPORTED.
  # The two adapters that predate contract 1.0.0 may keep it; it is closed to
  # every adapter added afterwards, or the deviation becomes the convention.
  LEGACY_VOCAB_ALLOWED="azuredevops github"
  while IFS= read -r adapter; do
    [ -n "$adapter" ] || continue
    platform="$(basename "$adapter" .sh)"
    aerr=0

    cap="$(board_adapter_declaration "$adapter" auth-capability 2>/dev/null)"
    # shellcheck disable=SC2194  # matching a constant SET against a variable pattern is the point
    case " federated user-session token-fallback " in
      *" $cap "*) ;;
      *) echo "FAIL: $adapter declares auth capability '$cap' (expected federated|user-session|token-fallback)"; aerr=1 ;;
    esac

    least="$(board_adapter_declaration "$adapter" auth-least-authority 2>/dev/null)"
    if [ "${#least}" -lt 10 ]; then
      echo "FAIL: $adapter states no least authority — a caller cannot tell what to grant it"
      aerr=1
    fi

    fallback="$(board_adapter_declaration "$adapter" auth-fallback-var 2>/dev/null)"
    if [ -z "$fallback" ]; then
      echo "FAIL: $adapter declares no @auth-fallback-var (use 'none' when it reads no credential)"
      aerr=1
    else
      # Configuration carries coordinates, never credentials; the environment is
      # the only place a credential may come from, and only the declared one.
      creds="$(grep -oE '\$\{?[A-Z][A-Z0-9_]*(PAT|TOKEN|SECRET|PASSWORD|KEY)[A-Z0-9_]*' "$adapter" \
        | sed 's/^\${\{0,1\}//' | LC_ALL=C sort -u)"
      for c in $creds; do
        if [ "$c" != "$fallback" ]; then
          echo "FAIL: $adapter reads credential-shaped \$$c but declares its fallback as '$fallback'"
          aerr=1
        fi
      done
    fi

    declared_contract="$(board_adapter_declaration "$adapter" port-contract 2>/dev/null)"
    if [ "${declared_contract%%.*}" != "$contract_major" ]; then
      echo "FAIL: $adapter answers to contract '$declared_contract', but the contract is at major $contract_major"
      aerr=1
    fi

    vocab="$(board_adapter_declaration "$adapter" failure-vocabulary 2>/dev/null)"
    case "$vocab" in
      strict) ;;
      legacy-exit2)
        case " $LEGACY_VOCAB_ALLOWED " in
          *" $platform "*) ;;
          *) echo "FAIL: $adapter declares the transitional '@failure-vocabulary: legacy-exit2'"
             echo "      Only the adapters that predate contract 1.0.0 ($LEGACY_VOCAB_ALLOWED) may."
             echo "      A new adapter must distinguish FAILED (3) from UNSUPPORTED (2)."
             aerr=1 ;;
        esac ;;
      *) echo "FAIL: $adapter declares failure vocabulary '$vocab' (expected strict|legacy-exit2)"; aerr=1 ;;
    esac

    # Implemented-or-UNSUPPORTED is a behavioural property the conformance suite
    # asserts; here we only require that the adapter is not missing operations
    # silently while claiming to be complete.
    missing_ops=""
    for op in $doc_ops; do
      board_adapter_declares_operation "$adapter" "$op" || missing_ops="${missing_ops:+$missing_ops }$op"
    done
    if [ -n "$missing_ops" ]; then
      echo "note: $platform does not implement: $missing_ops (reported as UNSUPPORTED — exit 2)"
    fi

    [ "$aerr" -eq 0 ] && echo "ok:   $adapter declaration ($cap, $vocab, contract $declared_contract)"
    [ "$aerr" -eq 0 ] || fail=1
  done <<<"$adapters"

  echo "== Board port: every supported platform has a mapping and a setup definition =="
  # REQ-510: an adapter without a board-structure mapping, or without a
  # followable setup definition, is a platform that only its author can use.
  mapping_checked=0
  while IFS= read -r adapter; do
    [ -n "$adapter" ] || continue
    mapping_checked=$((mapping_checked + 1))
    platform="$(basename "$adapter" .sh)"
    # The reference adapter provisions its own board on first use; it has no
    # board to set up and no operator to instruct.
    [ "$platform" = "mock" ] && continue
    perr=0
    profile="scripts/boards/${platform}-process.json"
    [ "$platform" = "azuredevops" ] && profile="scripts/boards/default-process.json"
    if [ -f "$profile" ]; then
      if ! bash scripts/boards/validate-board-structure.sh "$profile" >/dev/null 2>&1; then
        echo "FAIL: $profile does not satisfy the board-structure declaration:"
        bash scripts/boards/validate-board-structure.sh "$profile" 2>&1 | sed 's/^/      /'
        perr=1
      fi
    else
      echo "FAIL: platform '$platform' has an adapter but no board-structure mapping ($profile)"
      perr=1
    fi
    if ! setup="$(board_setup_definition "$platform" 2>/dev/null)"; then
      echo "FAIL: platform '$platform' has an adapter but no setup definition declaring 'Platform: $platform' under docs/board-setup/"
      perr=1
    fi
    [ "$perr" -eq 0 ] && echo "ok:   $platform has a mapping ($profile) and a setup definition ($setup)"
    [ "$perr" -eq 0 ] || fail=1
  done <<<"$adapters"
  if [ "$mapping_checked" -lt "$ADAPTER_FLOOR" ]; then
    echo "FAIL: only $mapping_checked adapters reached the mapping/setup check (floor $ADAPTER_FLOOR)"
    fail=1
  fi

  # The configuration contract in the document and load-config.sh's own
  # per-platform validation are two statements of the same fact. When they
  # drift, an operator follows the document and the port still fails closed.
  echo "== Board port: the documented configuration matches load-config.sh =="
  # load_config_required_vars <platform> — the SINGLE source of truth for
  # "which _missing_vars does load-config.sh actually require for this
  # platform", used by both the real loop below AND its own negative
  # control (the AB#535 lesson: a control that retypes its own copy of this
  # awk extraction can stay green after this one regresses).
  load_config_required_vars() {
    awk -v p="$1" '
      $0 ~ "^[[:space:]]*"p"\\)" {inblock = 1; next}
      inblock && /^[[:space:]]*;;/ {exit}
      inblock {
        while (match($0, /_missing_vars\+=\("[A-Z_]+"\)/)) {
          k = substr($0, RSTART, RLENGTH)
          gsub(/.*\("|"\).*/, "", k)
          print k
          $0 = substr($0, RSTART + RLENGTH)
        }
      }' scripts/boards/load-config.sh | LC_ALL=C sort -u
  }
  cfg_err=0
  cfg_checked=0
  # Capture the enumeration BEFORE consuming it. Reading it straight into the
  # loop with 2>/dev/null meant a renamed anchor — or any other parse failure —
  # produced an empty list, zero iterations, and an "ok". This check is only
  # worth having if it fails when it cannot run.
  cfg_platforms="$(board_contract_platforms 2>&1)" || cfg_platforms=""
  cfg_platforms="$(printf '%s\n' "$cfg_platforms" | grep -E '^[a-z][a-z0-9_-]*$' || true)"
  cfg_platform_count="$(printf '%s\n' "$cfg_platforms" | grep -c . || true)"
  if [ "$cfg_platform_count" -lt "$PLATFORM_FLOOR" ]; then
    echo "FAIL: parsed $cfg_platform_count platforms from the contract's configuration table (floor $PLATFORM_FLOOR)"
    echo "      An unparseable table must fail this gate, not skip it."
    fail=1
    cfg_platforms=""
  fi
  while IFS= read -r platform; do
    [ -n "$platform" ] || continue
    cfg_checked=$((cfg_checked + 1))
    # The keys load-config.sh actually requires for this platform.
    from_code="$(load_config_required_vars "$platform")"
    if ! from_doc="$(board_contract_config_keys "$platform" required 2>&1 | LC_ALL=C sort -u)"; then
      echo "FAIL: platform '$platform' — could not read its required keys from the contract"
      cfg_err=1
      continue
    fi
    if [ "$from_code" != "$from_doc" ]; then
      echo "FAIL: platform '$platform' — the contract's configuration table and load-config.sh disagree:"
      diff <(printf '%s\n' "$from_doc") <(printf '%s\n' "$from_code") | sed 's/^/      /'
      echo "      (< only in docs/board-port.md, > only in load-config.sh)"
      cfg_err=1
    fi
  done <<<"$cfg_platforms"
  if [ "$cfg_checked" -lt "$PLATFORM_FLOOR" ]; then
    echo "FAIL: only $cfg_checked platforms were compared against load-config.sh (floor $PLATFORM_FLOOR)"
    fail=1
  elif [ "$cfg_err" -eq 0 ]; then
    echo "ok:   the documented configuration contract matches load-config.sh ($cfg_checked platforms)"
  fi
  [ "$cfg_err" -eq 0 ] || fail=1

  # Negative controls: prove the three checks above actually fire on drift,
  # using an isolated mktemp fixture contract document (BOARD_CONTRACT_DOC
  # is overridable expressly for this) — never docs/board-port.md — so a
  # concurrent validate-config.sh run reading the real contract can never
  # observe it (the AB#544 lesson).
  board_neg_dir="$(mktemp -d "${TMPDIR:-/tmp}/validate-config-board-neg-dir.XXXXXX")"
  board_neg_doc="$board_neg_dir/board-port-fixture.md"
  cat >"$board_neg_doc" <<'BOARDFIXTURE'
Contract version: 1.0.0

<!-- contract:operations:begin -->

| Operation | Arguments | Output on stdout | PERFORMED means |
|---|---|---|---|
| `create_item` | `<type>` | id | exists |

<!-- contract:operations:end -->

<!-- contract:config:begin -->

| Platform | Required keys | Optional keys |
|---|---|---|
| `azuredevops` | `AZDO_ORG` | *(none)* |

<!-- contract:config:end -->
BOARDFIXTURE
  board_neg_doc_ops="$(BOARD_CONTRACT_DOC="$board_neg_doc" bash -c 'source scripts/boards/contract.sh; board_contract_operations' 2>/dev/null | LC_ALL=C sort)"
  board_neg_port_ops="$(board_port_public_operations 2>/dev/null | LC_ALL=C sort)"
  if [ -n "$board_neg_doc_ops" ] && [ "$board_neg_doc_ops" != "$board_neg_port_ops" ]; then
    echo "ok:   negative control — a fixture contract declaring only one operation disagrees with port.sh's real operation set, confirming the operation-set-agreement check above has teeth"
  else
    echo "FAIL: negative control — a fixture contract with a deliberately incomplete operation set was not caught; the operation-set-agreement check above cannot be trusted"
    fail=1
  fi

  # board_setup_definitions emits nothing (rc 0, empty stdout) against an
  # empty directory — it is board_setup_definition (singular), reading that
  # empty output, that fails for a given platform; assert the SAME lookup
  # the real gate performs (via board_setup_definitions | awk, exactly as
  # board_setup_definition itself does) comes back empty for a real
  # platform when pointed at the fixture directory.
  board_neg_setup_empty_dir="$(mktemp -d "${TMPDIR:-/tmp}/validate-config-board-neg-setup-empty-dir.XXXXXX")"
  board_neg_setup_hit="$(board_setup_definitions "$board_neg_setup_empty_dir" 2>/dev/null | awk -F'\t' -v p="github" '$1 == p {print $2; exit}')"
  if [ -n "$board_neg_setup_hit" ]; then
    echo "FAIL: negative control — a setup definition was found in a deliberately empty fixture directory; the platform-mapping/setup check above cannot be trusted"
    fail=1
  else
    echo "ok:   negative control — no setup definition is found for 'github' in an empty fixture directory, confirming the platform-mapping/setup check above has teeth"
  fi
  rm -rf "$board_neg_setup_empty_dir"

  board_neg_from_code="$(load_config_required_vars azuredevops)"
  board_neg_from_doc="$(BOARD_CONTRACT_DOC="$board_neg_doc" bash -c 'source scripts/boards/contract.sh; board_contract_config_keys azuredevops required' 2>/dev/null | LC_ALL=C sort -u)"
  if [ -n "$board_neg_from_code" ] && [ "$board_neg_from_code" != "$board_neg_from_doc" ]; then
    echo "ok:   negative control — load_config_required_vars, the SAME function the check above calls, disagrees with a fixture contract declaring only one config key for azuredevops, confirming the config-contract-agreement check above has teeth"
  else
    echo "FAIL: negative control — a fixture contract with a deliberately incomplete config-key set was not caught; the config-contract-agreement check above cannot be trusted"
    fail=1
  fi
  rm -rf "$board_neg_dir"
fi

# REQ-509 scenario 1: "no platform-specific board access shall exist outside an
# adapter". A caller that reaches the vendor API directly re-creates, one script
# at a time, exactly the per-platform special-casing the port was built to
# remove — and it does so invisibly, because it still works.
#
# Scope: executable shell, not prose. An agent or usage document that talks
# about the port necessarily NAMES the thing the port replaces — every current
# markdown hit is a prohibition ("do not reach for `az boards`"), a permission
# rule, or a worked example of what went wrong. A grep cannot tell an
# instruction from a prohibition, and a check with a dozen standing false
# positives is a check nobody reads. Executable board access is what this
# catches.
#
# The patterns below are deliberately wider than the obvious `az boards`. The
# first draft of this check had ZERO true positives while two real bypasses sat
# in this very directory: board-audit.sh assembles a dev.azure.com/_apis URL
# across several lines and reaches into the adapter's private
# $_AZDO_AUTH_HEADER, and detect-candidates.sh re-implements the AAD token
# probe by hand. A gate that cannot see the violations already in the tree is
# not evidence that the tree is clean — so each of those sites is now MARKED
# with the escape hatch rather than left invisible, and the marker names the
# work item that retires it. An unmarked bypass fails.
echo "== Board port: no platform-specific board access outside scripts/boards/ =="
leak=0
leak_scanned=0
BOARD_ACCESS_PATTERNS='az boards'
BOARD_ACCESS_PATTERNS="$BOARD_ACCESS_PATTERNS"'|dev\.azure\.com'
BOARD_ACCESS_PATTERNS="$BOARD_ACCESS_PATTERNS"'|_apis/(wit|work)'
BOARD_ACCESS_PATTERNS="$BOARD_ACCESS_PATTERNS"'|_AZDO_AUTH_HEADER'
BOARD_ACCESS_PATTERNS="$BOARD_ACCESS_PATTERNS"'|az account get-access-token --resource 499b84ac'
BOARD_ACCESS_PATTERNS="$BOARD_ACCESS_PATTERNS"'|gh (issue|project) (create|edit|close|delete|comment|item-edit)'
BOARD_ACCESS_PATTERNS="$BOARD_ACCESS_PATTERNS"'|gh api graphql'
while IFS= read -r -d '' f; do
  case "$f" in
    ./scripts/boards/*|./scripts/validate-config.sh) continue ;;
  esac
  leak_scanned=$((leak_scanned + 1))
  hits="$(grep -nE "$BOARD_ACCESS_PATTERNS" "$f" \
    | grep -v 'board-port-access-ok' || true)"
  if [ -n "$hits" ]; then
    while IFS= read -r h; do echo "FAIL: $f:$h"; done <<<"$hits"
    leak=1
  fi
done < <(find ./scripts ./home -type f -name '*.sh' -print0)
if [ "$leak_scanned" -lt 5 ]; then
  echo "FAIL: the board-access scan examined only $leak_scanned files — it is not looking where it should"
  fail=1
elif [ "$leak" -eq 0 ]; then
  echo "ok:   every board interaction outside scripts/boards/ goes through the port ($leak_scanned files scanned)"
else
  echo "      ^ board access belongs behind the port (scripts/boards/port.sh). Adding a"
  echo "        platform must not mean editing every caller. If a line is a legitimate"
  echo "        exception, mark it with a 'board-port-access-ok' comment and say why."
  fail=1
fi

# Negative control: prove the board-access pattern actually fires, tested
# against a synthetic string — never a file under the scanned tree — so a
# concurrent validate-config.sh run can never observe it (the AB#544
# lesson).
if printf '%s\n' 'az boards work-item show 123' | grep -qE "$BOARD_ACCESS_PATTERNS"; then
  echo "ok:   negative control — a synthetic 'az boards work-item show' line is caught by the board-access scan above, confirming it has teeth"
else
  echo "FAIL: negative control — a synthetic 'az boards work-item show' line was not caught; the board-access scan above cannot be trusted"
  fail=1
fi

# -----------------------------------------------------------------------------
# Forge port (docs/forge-port.md, scripts/forge/)
#
# The board was made pluggable and the code host was not: the harness reached
# for one vendor's CLI directly from its processes and specialists, which is the
# same coupling the board port exists to prevent, in the one place it was never
# applied. These checks are what stop it growing back — a contract that is not
# versioned drifts silently, and an adapter boundary nobody scans is a
# convention rather than a boundary.
# -----------------------------------------------------------------------------

echo "== Forge port contract (docs/forge-port.md) =="
forge_doc="docs/forge-port.md"
forge_port="scripts/forge/port.sh"
if [ ! -f "$forge_doc" ]; then
  echo "FAIL: $forge_doc not found — the forge port's contract is normative and must exist"
  fail=1
elif [ ! -f "$forge_port" ]; then
  echo "FAIL: $forge_port not found"
  fail=1
else
  # forge_contract_version_of <file> — the SINGLE source of truth for
  # "what Contract-Version does this forge-port doc declare", used by both
  # the real extraction below AND its own negative control (the AB#535
  # lesson: a control that retypes its own 'grep | awk' can stay green
  # after this one regresses).
  forge_contract_version_of() { grep -m1 '^Contract-Version:' "$1" | awk '{print $2}'; }

  # A contract without a version cannot show that it changed.
  forge_doc_version="$(forge_contract_version_of "$forge_doc")"
  if [ -z "$forge_doc_version" ]; then
    echo "FAIL: $forge_doc declares no 'Contract-Version:' line"
    fail=1
  else
    echo "ok:   $forge_doc declares Contract-Version: $forge_doc_version"
    forge_port_version="$(grep -m1 '^FORGE_CONTRACT_VERSION=' "$forge_port" | cut -d'"' -f2)"
    if [ "$forge_doc_version" = "$forge_port_version" ]; then
      echo "ok:   $forge_port implements contract version $forge_port_version"
    else
      echo "FAIL: $forge_port implements '$forge_port_version' but $forge_doc declares '$forge_doc_version'"
      fail=1
    fi
  fi

  # REQ-524: the contract states where authority comes from, per platform.
  if grep -qx '## Authorization' "$forge_doc"; then
    for want in 'federated' 'user-session' 'token-fallback'; do
      if ! grep -q "$want" "$forge_doc"; then
        echo "FAIL: $forge_doc § Authorization does not declare the '$want' auth capability"
        fail=1
      fi
    done
    echo "ok:   $forge_doc has an Authorization section declaring all three auth capabilities"
  else
    echo "FAIL: $forge_doc has no '## Authorization' section (REQ-524: every port contract declares how authority is obtained)"
    fail=1
  fi

  # The capability table is machine-read by the conformance suite; its markers
  # and the dispatcher's key registry must agree, or the suite silently checks
  # a different set than the contract declares.
  if grep -qx '## Capability declaration' "$forge_doc" \
     && grep -qx '<!-- capabilities:begin -->' "$forge_doc" \
     && grep -qx '<!-- capabilities:end -->' "$forge_doc" \
     && grep -qx '<!-- operations:begin -->' "$forge_doc" \
     && grep -qx '<!-- operations:end -->' "$forge_doc"; then
    doc_caps="$(awk '/^<!-- capabilities:begin -->$/ {f=1; next}
                     /^<!-- capabilities:end -->$/   {f=0}
                     f && /^\| `/ {split($0, a, "`"); print a[2]}' "$forge_doc" | LC_ALL=C sort | tr '\n' ' ')"
    port_caps="$(grep -m1 '^_FORGE_CAPABILITY_KEYS=' "$forge_port" | cut -d'"' -f2 | tr ' ' '\n' | grep -v '^$' | LC_ALL=C sort | tr '\n' ' ')"
    if [ -z "$doc_caps" ]; then
      echo "FAIL: $forge_doc declares no capability keys between its capability markers"
      fail=1
    elif [ "$doc_caps" = "$port_caps" ]; then
      echo "ok:   capability keys agree between $forge_doc and $forge_port"
    else
      echo "FAIL: capability keys differ between contract and dispatcher"
      echo "      $forge_doc: $doc_caps"
      echo "      $forge_port: $port_caps"
      fail=1
    fi
  else
    echo "FAIL: $forge_doc is missing its '## Capability declaration' section or the operations/capabilities markers the conformance suite enumerates from"
    fail=1
  fi

  # Negative control: prove the Contract-Version comparison actually fires
  # on drift, using an isolated mktemp copy of docs/forge-port.md whose
  # version line is mutated — never the tracked file itself — so a
  # concurrent validate-config.sh run can never observe it (the AB#544
  # lesson).
  forge_ver_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-forge-ver-neg-fixture.XXXXXX")"
  sed 's/^Contract-Version:.*/Contract-Version: 0.0.0-fixture/' "$forge_doc" >"$forge_ver_neg_fixture"
  forge_ver_neg_doc_version="$(forge_contract_version_of "$forge_ver_neg_fixture")"
  if [ -n "$forge_ver_neg_doc_version" ] && [ "$forge_ver_neg_doc_version" != "$forge_port_version" ]; then
    echo "ok:   negative control — forge_contract_version_of, the SAME function the check above calls, disagrees with scripts/forge/port.sh's real version on a mutated fixture, confirming the forge-contract-version check above has teeth"
  else
    echo "FAIL: negative control — a mutated Contract-Version fixture was not caught as disagreeing; the forge-contract-version check above cannot be trusted"
    fail=1
  fi
  rm -f "$forge_ver_neg_fixture"
fi

# REQ-524: configuration carries coordinates, never credentials. Committed
# config is the one place a credential must never be able to live, because a
# place a credential CAN live is a place one eventually gets committed.
echo "== Forge config carries no credential =="
forge_cred_vars='FORGE_TOKEN|FORGE_PAT|GH_TOKEN|GITHUB_TOKEN|AZURE_DEVOPS_EXT_PAT|AZURE_DEVOPS_PAT'
forge_cred=0
for f in forge.env templates/forge.env*.example; do
  [ -e "$f" ] || continue
  if grep -qE "^[[:space:]]*(export[[:space:]]+)?(${forge_cred_vars})=" "$f"; then
    echo "FAIL: $f assigns a credential variable — forge config is coordinates only"
    forge_cred=1
  else
    echo "ok:   $f carries no credential"
  fi
done
# The vendor-neutral parts of the port must not read a credential at all; only
# the two adapters with a declared fallback may name one, and load-config.sh
# names them solely to refuse them.
for f in scripts/forge/port.sh scripts/forge/mock.sh scripts/forge/lib.sh; do
  [ -e "$f" ] || continue
  if grep -qE "\\\$\{?(${forge_cred_vars})" "$f"; then
    echo "FAIL: $f reads a credential environment variable — only an adapter's declared fallback path may"
    forge_cred=1
  fi
done
[ "$forge_cred" -eq 0 ] || fail=1

# Negative control: prove the credential-pattern scan actually fires, using
# an isolated mktemp file — never forge.env or templates/forge.env*.example
# — so a concurrent validate-config.sh run can never observe it (the
# AB#544 lesson).
forge_cred_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-forge-cred-neg-fixture.XXXXXX")"
printf 'GH_TOKEN=ghp_deadbeef\n' >"$forge_cred_neg_fixture"
if grep -qE "^[[:space:]]*(export[[:space:]]+)?(${forge_cred_vars})=" "$forge_cred_neg_fixture"; then
  echo "ok:   negative control — a fixture assigning GH_TOKEN is caught by the forge-credential scan above, confirming it has teeth"
else
  echo "FAIL: negative control — a fixture assigning GH_TOKEN was not caught; the forge-credential scan above cannot be trusted"
  fail=1
fi
rm -f "$forge_cred_neg_fixture"

# AB#523 security review: board.env (and its template) is committed the same
# way forge.env is — coordinates only, per REQ-524 — but wasn't on this
# credential-scan surface, so a real AZURE_DEVOPS_(EXT_)PAT landing in it
# would pass this check even though it's a real, non-gitignored, tracked
# file. Gitignoring board.env/templates/board.env.example was considered and
# rejected: both are committed BY DESIGN (coordinates, never a credential —
# REQ-524's own contract), and a .gitignore entry has no effect on a path git
# already tracks anyway, so it would be a no-op that reads as a fix. The real
# defenses are (1) this lint, independent of gitleaks, and (2) .gitleaks.toml's
# azdo-figma-pat rule, which is keyed on these same identifiers regardless of
# which file they show up in.
echo "== Board config carries no credential =="
board_cred=0
for f in board.env templates/board.env*.example; do
  [ -e "$f" ] || continue
  if grep -qE "^[[:space:]]*(export[[:space:]]+)?(${forge_cred_vars})=" "$f"; then
    echo "FAIL: $f assigns a credential variable — board config is coordinates only"
    board_cred=1
  else
    echo "ok:   $f carries no credential"
  fi
done
[ "$board_cred" -eq 0 ] || fail=1

# Negative control: prove the credential-pattern scan actually fires for
# board config too, using an isolated mktemp file — never board.env or
# templates/board.env*.example — so a concurrent validate-config.sh run can
# never observe it (the AB#544 lesson).
board_cred_neg_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-board-cred-neg-fixture.XXXXXX")"
printf 'AZURE_DEVOPS_PAT=abc123\n' >"$board_cred_neg_fixture"
if grep -qE "^[[:space:]]*(export[[:space:]]+)?(${forge_cred_vars})=" "$board_cred_neg_fixture"; then
  echo "ok:   negative control — a fixture assigning AZURE_DEVOPS_PAT is caught by the board-credential scan above, confirming it has teeth"
else
  echo "FAIL: negative control — a fixture assigning AZURE_DEVOPS_PAT was not caught; the board-credential scan above cannot be trusted"
  fail=1
fi
rm -f "$board_cred_neg_fixture"

# The exit criterion of the forge port: no platform-specific code-host access
# outside the adapters. The allowlist below is the calibration against today's
# tree — each entry names the story that deletes the file, so the list can only
# shrink. An entry whose file no longer matches is itself a failure, which is
# what stops the allowlist outliving the debt it records.
echo "== Forge port: no code-host access outside scripts/forge/ =="
# Separators are [[:space:]]+ rather than a single space so `gh   pr  merge` and
# a line-wrapped invocation are caught too; `gh api repos/…` is matched in its
# quoted and leading-slash spellings; `az devops invoke --area git` is the raw
# REST route into the code host that `az repos` would otherwise hide.
forge_access_re='\bgh[[:space:]]+(pr|run|repo|release|workflow)[[:space:]]+[a-z-]+'
# `[^|;&]*` between `api` and the route, because flags — and flags carrying
# values — sit between them: `gh api -X PUT repos/o/r/pulls/1/merge` is exactly
# the reach into the code host this scan exists to catch, and an "api then
# route" pattern walked straight past it.
forge_access_re="${forge_access_re}"'|\bgh[[:space:]]+api[^|;&]*[[:space:]"'"'"'/]repos/'
forge_access_re="${forge_access_re}"'|\bgh[[:space:]]+api[[:space:]]+graphql'
forge_access_re="${forge_access_re}"'|\baz[[:space:]]+repos[[:space:]]+[a-z-]+'
forge_access_re="${forge_access_re}"'|\baz[[:space:]]+devops[[:space:]]+invoke[^\n]*--area[[:space:]]+git'

# TRANSITIONAL: file → the story that removes this call site. This list can only
# shrink; an entry whose file no longer matches is a failure below.
# Story 502 (Phase 5) emptied it: the orchestrator and devops-engineer agents are
# retired, pr-reviewer is renamed to reviewer and now reads PR metadata through
# scripts/forge/port.sh (no direct code-host call), and retrospective moved to
# docs/phase6-pending-agents/ (outside the scanned tree). No agent reaches a code
# host directly anymore. Keep it that way: a new entry means a new direct-access
# call site that should route through the forge port, and it names the story
# that removes it. AB#800 emptied it again: /external-status's collect.sh reads
# its pull-request lists through the port's list_proposals.
forge_access_allow=()
# Per-file pin for an allowlisted file: every code-host match in it must be
# exactly this subcommand (an ERE over the matched text). A file allowlisted
# for one read must not grow a second, different call site under the same
# entry — `gh pr merge` beside an allowlisted `gh pr list` is a FAIL, not an
# "allowlisted" line. EVERY allowlist entry must have one: an entry with no pin
# would be a whole-file exemption, and that is a FAIL below, so the pin cannot
# quietly be left off a future entry. "file|regex" pairs (bash 3.2 has no
# associative arrays). Empty while the allowlist is.
forge_access_only=()
# STRUCTURAL: operations the forge contract does not cover, so there is nothing
# to route them through. These do NOT shrink — they change only if the contract
# grows an operation for them.
forge_access_out_of_scope=(
  ".github/workflows/release.yml"               # `gh release create` — the contract (v1.0.0) has no release operation
)
# forge_access_pin_check <file> <regex> — the SINGLE source of truth for the
# per-file pin, used by the real gate below and by its negative control.
# Prints each match that is not the pinned subcommand; exit 1 if any.
forge_access_pin_check() {
  local bad
  bad="$(grep -oE "$forge_access_re" "$1" 2>/dev/null | grep -vE "$2" || true)"
  [ -z "$bad" ] && return 0
  printf '%s\n' "$bad" | sed 's/^/      /'
  return 1
}
# forge_access_pin_for <file> — the pin regex for an allowlisted file on stdout;
# exit 1 when the file has none. The SINGLE lookup, used by the gate and by its
# control below.
forge_access_pin_for() {
  local pin
  for pin in "${forge_access_only[@]:-}"; do
    [ -n "$pin" ] || continue
    if [ "$1" = "${pin%%|*}" ]; then
      printf '%s\n' "${pin#*|}"
      return 0
    fi
  done
  return 1
}
forge_access=0
forge_allow_hit=()
# Walk liveness: an allowlist with no entries proves nothing about the walk (no
# stale-entry check fires), so the walk proves itself — in EVERY root it scans.
# Each root is listed once, here, with one file the walk is certain to find
# under it; the find below walks exactly these roots, and the check after it
# requires every root's file. A walk that skipped a root (an edit to the find, a
# root that cannot be read) would otherwise pass on the others' files while a
# direct call site sat unscanned in the one missed. One sentinel per root cannot
# see a subdirectory the walk failed to enter, so find's own errors and exit
# status are kept too: any error inside a root is a FAIL, not a quieter scan.
# The root set itself is pinned by tests/harness/validate-config-forge-walk.bats
# (a call site planted under each root must be reported).
# "root|sentinel" pairs (bash 3.2 has no associative arrays).
forge_walk_roots=(
  "scripts|scripts/validate-config.sh"
  "home|home/hooks/gate-forge-landing.sh"
  ".github/workflows|.github/workflows/ci.yml"
)
forge_walk_dirs=()
forge_walk_list=""
forge_walk_hit=()
for r in "${forge_walk_roots[@]}"; do
  forge_walk_dirs+=("${r%%|*}")
  forge_walk_list="${forge_walk_list:+$forge_walk_list }${r#*|}"
  forge_walk_hit+=(0)
done
# find writes the file list to a temp file and its errors to a variable, so its
# exit status is its own (a process substitution's status is lost) and nothing
# it reports is discarded.
forge_walk_err=""
forge_walk_rc=0
if ! forge_walk_files="$(mktemp "${TMPDIR:-/tmp}/validate-config-forge-walk-files.XXXXXX")"; then
  echo "FAIL: could not make a temp file for the code-host-access walk; the scan below scanned nothing"
  forge_walk_files=/dev/null
  forge_walk_rc=1
else
  forge_walk_err="$(find "${forge_walk_dirs[@]}" -type f \
    \( -name '*.sh' -o -name '*.md' -o -name '*.yml' -o -name '*.yaml' \) -print0 2>&1 >"$forge_walk_files")" \
    || forge_walk_rc=$?
fi
forge_walk_n=0
while IFS= read -r -d '' f; do
  forge_walk_n=$((forge_walk_n + 1))
  # Exact comparison per root: a substring match against a joined list could be
  # satisfied by a path that merely contains a sentinel's name.
  forge_walk_i=0
  for r in "${forge_walk_roots[@]}"; do
    [ "$f" = "${r#*|}" ] && forge_walk_hit[forge_walk_i]=1
    forge_walk_i=$((forge_walk_i + 1))
  done
  case "$f" in
    scripts/forge/*) continue ;;                # the adapters ARE the sanctioned route
    scripts/boards/*) continue ;;               # the BOARD port's own adapters: work-item access, a different sanctioned boundary
    scripts/validate-config.sh) continue ;;     # this file carries the scan pattern itself
  esac
  for oos in "${forge_access_out_of_scope[@]}"; do
    [ "$f" = "$oos" ] && continue 2
  done
  # DEFERRED: AB#821 — unreadable-file-skipped-silently
  n="$(grep -cE "$forge_access_re" "$f" 2>/dev/null || true)"
  [ "${n:-0}" -eq 0 ] && continue
  allowed=0
  if [ "${#forge_access_allow[@]}" -gt 0 ]; then
    for a in "${forge_access_allow[@]}"; do
      [ "$f" = "$a" ] && { allowed=1; forge_allow_hit+=("$a"); break; }
    done
  fi
  if [ "$allowed" -eq 1 ]; then
    if ! pin_re="$(forge_access_pin_for "$f")"; then
      echo "FAIL: $f is allowlisted with no pin in forge_access_only — an unpinned entry is a whole-file exemption; pin it to the one subcommand it is allowed"
      forge_access=1
    elif ! forge_access_pin_check "$f" "$pin_re"; then
      echo "FAIL: $f is allowlisted only for '$pin_re', but the call site(s) above are something else; route them through scripts/forge/port.sh"
      forge_access=1
    else
      echo "ok:   $f — $n allowlisted call site(s), each the pinned '$pin_re', awaiting the story that deletes the file"
    fi
  else
    echo "FAIL: $f reaches a code host directly ($n call site(s)); route it through scripts/forge/port.sh"
    grep -nE "$forge_access_re" "$f" | sed 's/^/      /'
    forge_access=1
  fi
done <"$forge_walk_files"
[ "$forge_walk_files" = /dev/null ] || rm -f "$forge_walk_files"
if [ "$forge_walk_rc" -ne 0 ] || [ -n "$forge_walk_err" ]; then
  echo "FAIL: the code-host-access walk's find exited $forge_walk_rc, reporting any errors below — part of a root went unscanned, so a clean scan above is not a scan of the tree"
  [ -n "$forge_walk_err" ] && printf '%s\n' "$forge_walk_err" | sed 's/^/      /'
  forge_access=1
fi
forge_walk_missing=""
forge_walk_i=0
for r in "${forge_walk_roots[@]}"; do
  case "${r#*|}" in
    "${r%%|*}"/*)
      [ "${forge_walk_hit[forge_walk_i]}" -eq 1 ] || forge_walk_missing="${forge_walk_missing} ${r#*|}" ;;
    *) forge_walk_missing="${forge_walk_missing} ${r#*|} (not under its root ${r%%|*})" ;;
  esac
  forge_walk_i=$((forge_walk_i + 1))
done
if [ -n "$forge_walk_missing" ]; then
  echo "FAIL: the code-host-access walk visited $forge_walk_n files and did not reach:${forge_walk_missing} — a clean scan above did not scan every root"
  forge_access=1
elif [ "$forge_walk_rc" -eq 0 ] && [ -z "$forge_walk_err" ]; then
  echo "ok:   the code-host-access walk visited $forge_walk_n files without a find error, a known file in each of its ${#forge_walk_roots[@]} roots among them (${forge_walk_list}), so a clean scan above is a scan of the tree"
fi
if [ "${#forge_access_allow[@]}" -gt 0 ]; then
  for a in "${forge_access_allow[@]}"; do
    still=0
    for h in "${forge_allow_hit[@]:-}"; do
      [ "$h" = "$a" ] && still=1
    done
    if [ "$still" -eq 0 ]; then
      echo "FAIL: allowlist entry '$a' no longer reaches a code host (or no longer exists) — delete the entry"
      forge_access=1
    fi
  done
fi
if [ "$forge_access" -eq 0 ]; then
  echo "ok:   no unallowlisted code-host access outside scripts/forge/"
else
  fail=1
fi

# Negative control: prove the code-host-access pattern actually fires,
# tested against a synthetic string — never a file under the scanned tree —
# so a concurrent validate-config.sh run can never observe it (the AB#544
# lesson).
if printf '%s\n' 'gh pr merge 123' | grep -qE "$forge_access_re"; then
  echo "ok:   negative control — a synthetic 'gh pr merge' line is caught by the code-host-access scan above, confirming it has teeth"
else
  echo "FAIL: negative control — a synthetic 'gh pr merge' line was not caught; the code-host-access scan above cannot be trusted"
  fail=1
fi
# Negative controls for the per-file pin, run WHATEVER the allowlist holds (a
# control looping over the entries asserts nothing when there are none). On an
# isolated mktemp fixture — never a file under the scanned tree: a fixture
# holding only `gh pr list` passes a `gh pr list` pin through
# forge_access_pin_check, the gate's own function, and the same fixture with a
# `gh pr merge` added fails it. And the gate's pin lookup must answer "no pin"
# for a file that has none, or the unpinned-entry FAIL above could never fire.
pin_ctl_re='^gh[[:space:]]+pr[[:space:]]+list$'
if ! pin_fixture="$(mktemp "${TMPDIR:-/tmp}/validate-config-pin-fixture.XXXXXX")"; then
  echo "FAIL: negative control — could not make a fixture to test the per-file pin; the pin above is unproven"
  fail=1
else
  printf '%s\n' 'gh pr list --repo o/r --json number' >"$pin_fixture"
  if ! forge_access_pin_check "$pin_fixture" "$pin_ctl_re" >/dev/null; then
    echo "FAIL: negative control — a fixture holding only the pinned 'gh pr list' fails its own pin; the control below proves nothing"
    fail=1
  else
    printf '%s\n' 'gh pr merge 1 --squash' >>"$pin_fixture"
    if forge_access_pin_check "$pin_fixture" "$pin_ctl_re" >/dev/null; then
      echo "FAIL: negative control — a fixture pinned to 'gh pr list' with a 'gh pr merge' added passed its pin; the per-file pin above cannot be trusted"
      fail=1
    else
      echo "ok:   negative control — a fixture pinned to 'gh pr list' with a 'gh pr merge' added is caught by its pin, confirming it has teeth"
    fi
  fi
  rm -f "$pin_fixture"
fi
# The lookup, against a synthetic pin list in a subshell (the real list is not
# touched): it must answer the pin of a pinned file, and "no pin" for an
# unpinned one — both beside a pinned entry and with no pins at all.
if [ "$(forge_access_only=("synthetic/pinned.sh|^gh pr list\$"); forge_access_pin_for "synthetic/pinned.sh")" = '^gh pr list$' ] \
   && ! (forge_access_only=("synthetic/pinned.sh|^gh pr list\$"); forge_access_pin_for "synthetic/unpinned-entry.sh" >/dev/null) \
   && ! (forge_access_only=(); forge_access_pin_for "synthetic/unpinned-entry.sh" >/dev/null); then
  echo "ok:   negative control — the pin lookup answers a pinned file's pin and no pin for a file that has none, so an unpinned allowlist entry is a FAIL above"
else
  echo "FAIL: negative control — the pin lookup misjudged a synthetic pinned or unpinned entry; an unpinned allowlist entry could pass the scan above"
  fail=1
fi

# -----------------------------------------------------------------------------
# AB#544: PR #79 merged RED because `gh pr checks | tail && gh pr merge` gates
# on the exit of `tail` (which exits 0 regardless of whether the checks
# passed), not on `gh pr checks` itself. The same defect class recurred twice
# more: `query_stale_claims` fed through a process substitution straight into
# a `while` loop (the loop's exit is not the query's), and the board-ops claim
# loop. The general convention lives in change-flow.md § "Never gate on a
# piped command's exit" — this is a deliberately NARROW static scan, not a
# proof of that convention (see change-flow.md for the residuals a reviewer
# still has to catch by eye: a capture that discards its own `$?`, a missing
# `set -o pipefail`, and a defect split across a `\`-line-continuation all
# read as compliant to a pattern match).
#
# Review round 2 (independent pr-review + security-review) widened this scan
# twice over what shipped first:
#   1. MASKING STAGE: not just `| tail`/`| head`/`<(` — `cat`, `tee`, `sed`,
#      `awk`, `grep`, `wc`, `tr`, `sort` and `uniq` mask an upstream exit
#      identically (they all normally exit on THEIR OWN success, regardless
#      of what fed them), so a scan that only named `tail`/`head` missed
#      `| cat && merge`, `| wc -l && merge`, etc.
#   2. VERB: not just bare `land`/`merge`/`commit` — this codebase's actual
#      sanctioned landing calls are `land_proposal` (scripts/forge/port.sh),
#      and `enqueue`/`integrate` (scripts/forge/queue.sh); POSIX `\b` treats
#      `_` as a word character, so `\bland\b` never matched `land_proposal`,
#      and the first cut of this gate caught only the one call
#      (`gh pr merge`) that ANOTHER gate ("no code-host access outside
#      scripts/forge/") already bans in this scope — i.e. it was catching
#      nothing this codebase could actually ship. `push` is included too
#      (a masked `git push` is the same class of danger).
#
# Residual, disclosed rather than chased: this is still a per-LINE scan, so
# a masking pipe and its `&&` split across a `\` continuation, or wrapped
# onto a second physical line, evades it — see change-flow.md's note.
#
# Scope: home/skills/drain/ and home/hooks/ — the two places an agent reads
# these files AS instructions to execute, not merely as prose about a topic
# that happens to mention gh/git. A worked "WRONG" example in the docs opts
# out with a trailing `<!-- pipe-mask-example -->` marker, the same
# convention the single-stack scan above uses for `<!-- stack-list -->`
# (change-flow.md's own worked example uses non-matching placeholder verbs
# instead, so the marker is not exercised today — it stays documented as an
# escape hatch for a future worked example that needs the literal shape).
#
# Fail-closed on path drift (review round 2, security finding): a renamed or
# emptied home/skills/drain/ or home/hooks/ must not silently enumerate zero
# files and print "ok". pipe_mask_path_check asserts each declared scan
# target both EXISTS and enumerates at least one .sh/.md file; either failure
# is a build FAIL, not a silent pass.
# -----------------------------------------------------------------------------
echo "== Piped commands are not gated on directly (AB#544) =="
pipe_mask_re='(\|[[:space:]]*(cat|tee|sed|awk|grep|wc|tr|sort|uniq|tail|head)\b|<\()[^&]{0,80}&&[^&]{0,60}\b(land_proposal|land|enqueue|integrate|merge|commit|push)\b'

# pipe_mask_path_check <path> — the SINGLE source of truth for "is this scan
# target trustworthy", used by both the real gate below and its own
# fail-closed negative control, so a control that re-implements this inline
# cannot stay green after the real check regresses (the AB#535 lesson).
# FAILs (rather than silently skipping) when the path is missing OR
# enumerates zero .sh/.md files — a renamed or emptied directory is drift,
# not "nothing to report".
pipe_mask_path_check() {
  local p="$1" cnt
  if [ ! -d "$p" ]; then
    echo "FAIL: pipe-mask scan target '$p' does not exist (renamed or removed?) — the gate cannot fail closed on drift unless every declared target is verified present"
    return 1
  fi
  cnt="$(find "$p" -type f \( -name '*.sh' -o -name '*.md' \) 2>/dev/null | wc -l | tr -d ' ')"
  if [ "${cnt:-0}" -eq 0 ]; then
    echo "FAIL: pipe-mask scan target '$p' exists but enumerates ZERO .sh/.md files — treat an emptied directory as drift, not a silent pass"
    return 1
  fi
  return 0
}

# pipe_mask_scan_file <file> — the SINGLE source of truth for "does this file
# carry the #79 shape", used by both the real per-file loop below and the
# traversal-level control, for the same reason.
pipe_mask_scan_file() {
  local f="$1" hits
  hits="$(grep -nE "$pipe_mask_re" "$f" 2>/dev/null | grep -v 'pipe-mask-example' || true)"
  if [ -n "$hits" ]; then
    while IFS= read -r h; do echo "FAIL: $f:$h"; done <<<"$hits"
    return 1
  fi
  return 0
}

pipe_mask_paths=(home/skills/drain home/hooks)
pipe_mask=0
for p in "${pipe_mask_paths[@]}"; do
  pipe_mask_path_check "$p" || pipe_mask=1
done
if [ "$pipe_mask" -eq 0 ]; then
  while IFS= read -r -d '' f; do
    pipe_mask_scan_file "$f" || pipe_mask=1
  done < <(find "${pipe_mask_paths[@]}" -type f \( -name '*.sh' -o -name '*.md' \) -print0 2>/dev/null)
fi
if [ "$pipe_mask" -eq 0 ]; then
  echo "ok:   no piped-exit-masked gate (the #79 shape) in ${pipe_mask_paths[*]} (both scan targets present and non-empty)"
else
  echo "      ^ capture the command's own output into a variable and test \$? on it, or set pipefail explicitly — see change-flow.md § 'Never gate on a piped command's exit'."
  fail=1
fi

# Negative controls: prove the scan actually fires on the shapes this
# codebase can actually ship — not just the one call (`gh pr merge`) a
# DIFFERENT gate already bans in this scope. One fixture per sanctioned
# landing call, plus one non-tail/head masking stage.
#
# AB#544 review round 4: these were originally `printf '...' | grep -qE
# "$pipe_mask_re"`. That is the SAME SIGPIPE-under-pipefail race documented
# in gate_falsification_check below — `grep -q` can exit (and close its read
# end) before `printf`'s write completes under scheduler pressure, and
# pipefail then reports the pipeline's status as the writer's 141, not the
# reader's real result. `<<<'...'` (a herestring) has no separate writer
# PROCESS at all — bash populates it itself before grep ever starts — so
# there is nothing to SIGPIPE. Kept as `grep -E` (not bash's `[[ =~ ]]`)
# because `\b` is a GNU grep extension bash's own regex engine does not
# honor the same way (verified: `[[ "…" =~ $pipe_mask_re ]]` silently
# mismatched vs. `grep -E` for these exact fixtures) — switching engines
# would have quietly changed what the controls prove.
# shellcheck disable=SC2016 # single-quoted on purpose: these are literal fixture text, never meant to expand
if grep -qE "$pipe_mask_re" <<<'gh pr checks "$id" | tail && gh pr merge "$id"'; then
  echo "ok:   negative control — a synthetic \`gh pr checks | tail && gh pr merge\`-shaped line is caught by the pipe-mask scan"
else
  echo "FAIL: negative control did not fire — the pipe-mask scan above has regressed and can no longer be trusted to catch PR #79's defect class"
  fail=1
fi
# shellcheck disable=SC2016 # single-quoted on purpose: literal fixture text, never meant to expand
if grep -qE "$pipe_mask_re" <<<'checks | tail && land_proposal "$id"'; then
  echo "ok:   negative control — a synthetic \`| tail && land_proposal\`-shaped line (this repo's real landing call, scripts/forge/port.sh) is caught"
else
  echo "FAIL: negative control did not fire — the pipe-mask scan does not catch a masked \`land_proposal\` call, the actual landing call this codebase uses"
  fail=1
fi
# shellcheck disable=SC2016 # single-quoted on purpose: literal fixture text, never meant to expand
if grep -qE "$pipe_mask_re" <<<'checks | tail && bash scripts/forge/queue.sh enqueue "$id"'; then
  echo "ok:   negative control — a synthetic \`| tail && queue.sh enqueue\`-shaped line is caught"
else
  echo "FAIL: negative control did not fire — the pipe-mask scan does not catch a masked \`enqueue\` call"
  fail=1
fi
# shellcheck disable=SC2016 # single-quoted on purpose: literal fixture text, never meant to expand
if grep -qE "$pipe_mask_re" <<<'checks | tail && bash scripts/forge/queue.sh integrate'; then
  echo "ok:   negative control — a synthetic \`| tail && queue.sh integrate\`-shaped line is caught"
else
  echo "FAIL: negative control did not fire — the pipe-mask scan does not catch a masked \`integrate\` call"
  fail=1
fi
# shellcheck disable=SC2016 # single-quoted on purpose: literal fixture text, never meant to expand
if grep -qE "$pipe_mask_re" <<<'checks | cat && git commit -m "x"'; then
  echo "ok:   negative control — a \`| cat\` masking stage (not just tail/head) chained into a commit is caught"
else
  echo "FAIL: negative control did not fire — the pipe-mask scan only catches tail/head masking stages, not cat/sed/awk/grep/wc/tr/sort/uniq"
  fail=1
fi
# Positive control: prove the corrected capture-then-check form is NOT
# flagged — a scan that also fires on the fix would just move the pain.
# shellcheck disable=SC2016 # single-quoted on purpose: literal fixture text, never meant to expand
if grep -qE "$pipe_mask_re" <<<'out="$(gh pr checks "$id" 2>&1)" || exit 1; gh pr merge "$id"'; then
  echo "FAIL: positive control failed — the pipe-mask scan flagged the corrected capture-then-check form as if it were the #79 shape"
  fail=1
else
  echo "ok:   positive control — the corrected capture-then-check form is not flagged by the pipe-mask scan"
fi

# Traversal-level control (review round 2, security finding): the negative
# controls above exercise the REGEX in isolation — they never prove
# pipe_mask_scan_file, the same function the gate itself calls per file,
# still works on a real file on disk (not just a string piped to grep).
#
# Review round 3 (CI-red finding): this MUST NOT write into home/hooks/ or
# home/skills/drain/ — those are the live, shared, scanned trees, and CI runs
# several bats files (req-425.bats, req-481.bats) that each invoke
# validate-config.sh concurrently (`bats --jobs N`). A fixture written and
# then deleted inside the real scanned tree is a transient race: a sibling
# run's own pipe-mask scan (or the unrelated "hooks are executable"
# scan) can observe the file mid-write and spuriously FAIL — reproduced with
# 8 concurrent runs, tanking unrelated tests (req-425.bats:397). The fixture
# only needs to be a real file on disk for pipe_mask_scan_file to exercise —
# it does not need to sit under the scanned tree, because the find-traversal
# itself (dir presence, non-empty) is already covered by the separate
# pipe_mask_path_check fail-closed control below. An isolated mktemp -d,
# entirely outside home/hooks/ and home/skills/drain/, proves the same thing
# with zero risk of a concurrent sibling run ever seeing it.
pipe_mask_trav_dir="$(mktemp -d "${TMPDIR:-/tmp}/pipe-mask-544.XXXXXX")"
pipe_mask_trav_fixture="$pipe_mask_trav_dir/traversal-fixture.sh"
# shellcheck disable=SC2016 # single-quoted on purpose: literal fixture text, never meant to expand
printf '#!/usr/bin/env bash\nchecks | tail && land_proposal "$id"\n' >"$pipe_mask_trav_fixture"
pipe_mask_trav_out="$(pipe_mask_scan_file "$pipe_mask_trav_fixture")"
pipe_mask_trav_rc=$?
rm -rf "$pipe_mask_trav_dir"
if [ "$pipe_mask_trav_rc" -eq 1 ] && printf '%s' "$pipe_mask_trav_out" | grep -qF "$pipe_mask_trav_fixture"; then
  echo "ok:   traversal control — a land_proposal-shaped fixture on disk (an isolated mktemp -d, never under home/hooks/ or home/skills/drain/) is caught by the real per-file check, not just the regex in isolation"
else
  echo "FAIL: traversal control — a fixture on disk was not caught (or misreported) by pipe_mask_scan_file"
  fail=1
fi

# Fail-closed control (review round 2, security finding): prove
# pipe_mask_path_check actually fails a scan target that enumerates zero
# files — the exact shape a rename or accidental empty of home/hooks/ or
# home/skills/drain/ would produce — rather than the "find on a missing path
# just silently yields nothing" default bash/find behavior.
if pipe_mask_path_check "/nonexistent-pipe-mask-544-$$" >/dev/null 2>&1; then
  echo "FAIL: fail-closed control — pipe_mask_path_check accepted a nonexistent scan target; a renamed home/hooks/ or home/skills/drain/ would now pass silently"
  fail=1
else
  echo "ok:   fail-closed control — pipe_mask_path_check rejects a scan target that does not exist, confirming the gate cannot silently pass on a renamed/removed directory"
fi

# -----------------------------------------------------------------------------
# REQ-512 (AB#516): the integration queue is the only route onto a default
# branch. The port's landing gate makes ONE landing safe; it cannot make a
# landing safe against a base that moved after the proposal went green, because
# it gates the proposal's own head. Only the queue gates the PROSPECTIVE MERGED
# RESULT, so a landing call from anywhere else is a bypass by construction — not
# of a policy, of the one invariant the queue exists to hold.
#
# The queue's own behaviour is proved in tests/harness/integration-queue.bats;
# this static scan is what stops a NEW call site from quietly reintroducing the
# direct route the queue replaced. It is deliberately a call-site pattern and
# not a bare word, so prose that NAMES the operation (this comment, the
# contract, a reference doc explaining what the queue calls) is not a finding.
#
# TWO spellings are matched, because a bypass has two shapes and the first cut
# of this gate caught only one of them:
#
#   1. INVOKED:  `port.sh land_proposal`, `"$FORGE" land_proposal`,
#      `"${FORGE_PORT}" land_proposal`, `"$PORT" land_proposal` — a path or
#      ANY variable holding one, followed by the operation. The variable's
#      name is not evidence: a bypass does not have to call its handle
#      `$FORGE`, and matching only FORGE-ish names caught the polite spelling
#      and missed the rest.
#   2. SOURCED:  `source scripts/forge/port.sh` on one line and a bare
#      `land_proposal "$id" …` on another. This is the idiom queue.sh itself
#      uses, so it is not hypothetical — it is the cheapest possible bypass,
#      and a pattern that required a path on the same line missed it entirely.
#      Matched as a call in command position (line start, or after ; & | ( { or
#      then/else/do — those three at line start as well as mid-line, since a
#      wrapped `if` puts `then` in column one), which is why
#      `_adapter_land_proposal`, the function definition, and backticked prose
#      are not findings.
#
# Residual, documented rather than chased: this matches SPELLINGS, so a call
# assembled at runtime — `eval "land_proposal $id …"` — is invisible to it. A
# pattern that tried to catch arbitrary string construction would match prose
# and stop being trusted, which is worse than a named gap.
#
# The exemptions are LITERAL FILENAMES, not a directory prefix. `scripts/forge/*`
# exempted every adapter present and every one ever added — including any
# adapter that decided to call the port's landing operation directly, which is
# precisely the bypass. Only the three files that legitimately hold the string
# are named.
# -----------------------------------------------------------------------------
echo "== Integration queue: nothing lands outside it =="
queue_bypass_re='((port\.sh|\$\{?[A-Za-z_][A-Za-z0-9_]*\}?"?)[[:space:]]+land_proposal)|((^|[;&|({]|(^|[[:space:]])(then|else|do))[[:space:]]*land_proposal[[:space:]])'
queue_bypass=0
while IFS= read -r -d '' f; do
  case "$f" in
    # The port that DEFINES the operation, and the queue that is the one
    # legitimate caller of it.
    scripts/forge/port.sh|scripts/forge/queue.sh) continue ;;
    # This file carries the scan pattern and the permission-entry strings.
    scripts/validate-config.sh) continue ;;
    # The queue's own suite PLANTS these spellings to prove this gate fails on
    # them (tests/gate-falsification.manifest). A gate that fired on its own
    # falsification fixtures could never be falsified.
    tests/harness/integration-queue.bats) continue ;;
    # AB#639: the landing GATE's own fixtures. gate-forge-landing.sh must fire
    # on every spelling of the landing call, so its suite has to feed it those
    # spellings verbatim — as strings handed to a hook on stdin, never as a
    # command anything executes. Same shape of exemption as the queue's suite
    # above, and named as a single file for the same reason.
    tests/harness/gate-forge-landing.bats) continue ;;
    # The port's conformance suite CERTIFIES land_proposal, so it has to call
    # it: that is the one place where a direct call is the point rather than a
    # bypass. Named as a file, not waved through as a directory.
    tests/harness/forge-conformance.bats) continue ;;
  esac
  n="$(grep -cE "$queue_bypass_re" "$f" 2>/dev/null || true)"
  [ "${n:-0}" -eq 0 ] && continue
  echo "FAIL: $f lands a change outside the integration queue ($n call site(s))"
  grep -nE "$queue_bypass_re" "$f" | sed 's/^/      /'
  echo "      Offer the change to scripts/forge/queue.sh instead — see"
  echo "      home/skills/drain/references/change-flow.md § Publishing."
  queue_bypass=1
# `tests` and `templates` are scanned too: a bypass planted in a test helper or
# shipped in a project template reaches a default branch exactly as fast as one
# in scripts/, and leaving them out left two open doors.
done < <(find scripts home tests templates .github/workflows -type f \
           \( -name '*.sh' -o -name '*.bash' -o -name '*.bats' -o -name '*.md' \
              -o -name '*.yml' -o -name '*.yaml' \) -print0 2>/dev/null)
if [ "$queue_bypass" -eq 0 ]; then
  echo "ok:   no landing call site outside the integration queue"
else
  fail=1
fi

# -----------------------------------------------------------------------------
# REQ-543 (AB#546): a gate — hook or validate-config.sh section — is not
# evidence that anything is enforced until something has been shown to make it
# FAIL. Seven "passes that proved nothing" reached review before this was a
# gate itself: a check with no failing fixture cannot tell "detects the bad
# shape" from "never runs" from "runs and always says ok". This section is
# the mechanical backstop — it does not write falsification artifacts, it
# only proves every enforcement mechanism HAS one, either as real evidence
# (checked, not trusted — see below) or as a named debt on a shrinking
# allowlist.
#
# Review round: the first cut of this gate verified only that an "anchor"
# string appeared SOMEWHERE in a named file — which a `covered` entry could
# satisfy by pointing at scripts/validate-config.sh and quoting the gate's
# OWN `== ... ==` header back as the anchor. Zero falsification, green.
# Everything below this comment exists to close exactly that hole:
#   1. a self-header dodge is rejected outright — an anchor that IS (or
#      contains, or is contained by) the gate's own title text is refused,
#      whatever it points at;
#   2. an anchor shorter than MIN_ANCHOR_LEN is refused — a generic prefix
#      like "ok:" would otherwise match every control-assertion line in the
#      file and prove nothing about THIS gate specifically;
#   3. evidence in scripts/validate-config.sh must land the anchor on a line
#      that is ITSELF an executed ok:/FAIL: control assertion (the
#      classify_hook_cmd/bash-3.2 convention), not a comment or a header, AND
#      (AB#549) that assertion must sit inside a CONDITIONAL branch — an
#      unconditional echo that always prints `ok: ... control` proves nothing;
#   4. evidence in a bats file must be an actual `@test "..."` line, AND that
#      test must carry its own `# @falsifies <gate-id>` tag in the 3 lines
#      above it — the tag states the test's FALSIFICATION purpose in a form
#      this check can verify, rather than inferring it from prose.
# This is a STATIC, structural check, not a dynamic one: it does not re-run
# every bats test or re-execute every validate-config.sh control in
# isolation here (that would mean sandboxing dozens of controls inside this
# gate) — it verifies the SHAPE that proves a real, already-executing
# assertion is there, and requires the tag that names its purpose.
#
# tests/gate-falsification.manifest is the single source of truth for what is
# covered vs allowlisted; tests/gate-falsification.baseline is the reviewed
# ratchet AND the work-item ledger for allowlist entries (see its header). A
# new gate arriving pre-allowlisted with a same-commit AB# is blocked unless
# that exact `<gate-id>|<AB#>` pair is ALSO present in the baseline — making
# the exemption a second, explicit, reviewable line, not a manifest default.
# -----------------------------------------------------------------------------

echo "== Enforcement gates carry a falsification artifact (REQ-543) =="
FALSIFICATION_MANIFEST="tests/gate-falsification.manifest"
FALSIFICATION_BASELINE="tests/gate-falsification.baseline"
MIN_ANCHOR_LEN=20

# gate_title <gate-id> — strip the hook:/section:/script: prefix, for the
# self-header anchor ban below.
# shellcheck disable=SC2329  # called by gfc_check_row, a gfc_rows callback
gate_title() {
  case "$1" in
    hook:*) printf '%s' "${1#hook:}" ;;
    section:*) printf '%s' "${1#section:}" ;;
    script:*) printf '%s' "${1#script:}" ;;
    *) printf '%s' "$1" ;;
  esac
}

# gfc_anchor_conditional <file> <anchor> — AB#549 (REQ-543 hardening).
#
# The interim narrowing of the "unconditional-echo dodge" the AB#546 review
# named: verifying a `covered` in-file anchor lands on an executed
# `echo "ok:/FAIL: ... control ..."` line is not enough — an UNCONDITIONAL
# echo (one that runs every time, outside any if/elif/else branch) prints
# `ok: ... control` regardless of outcome and proves nothing. So for every
# control-echo line that carries the anchor, this checks the line sits INSIDE
# a conditional branch: the nearest preceding non-blank, non-comment line at a
# strictly SMALLER indentation (its structural encloser) must be an
# `if`/`elif`/`then`/`else` opener, or a GENUINE `case` pattern arm — a line
# ending in `)` whose own parent is a `case ... in` opener and which is not an
# assignment/array/arith paren form (`x=$(...)`, `arr=(...)`, `$((...))`). A
# bare `)`-terminated line does NOT qualify (AB#549 review).
#
# Found via a single forward pass with a monotonic indent stack (top of stack
# is always the nearest strictly-smaller-indent line seen so far) — pure bash,
# read from the file by redirection into a while-loop, so there is no pipe into
# an early-exiting reader and therefore no SIGPIPE-under-pipefail race (the
# same hazard documented at length in the in-file branch below).
#
# Returns: 0 = anchor is on at least one control-echo line and EVERY such line
# is conditional; 2 = anchor is on no control-echo line at all; 3 = anchor is
# on a control-echo line that is NOT recognized as conditional (prints that
# line number) — either genuinely unconditional, or a shape this static check
# deliberately does not vouch for.
#
# HONEST SCOPE — what this STRUCTURAL check does and does NOT prove:
#   - It accepts an if/elif/then/else branch and a genuine case-pattern arm.
#   - It CANNOT tell a real guard from an always-true one: `if true; then echo
#     "ok: ...control"` is accepted though it runs every time. Detecting that
#     needs DYNAMIC re-execution (mutate the referenced control against a live
#     gate, assert it goes red) — the documented follow-up, not closed here.
#   - The bats `@falsifies`-tag path is likewise static (tag present/absent),
#     not proof the test actually falsifies anything — same dynamic follow-up.
#   - It fails CLOSED (rc 3) on shapes it does not model: a single-line
#     `if cond; then echo "ok:...control"; fi` (the echo is not the leading
#     token, so it is not seen as a control line at all -> rc 2), and a
#     while/for/until loop BODY (a loop is intentionally not a "conditional"
#     encloser, so a loop-gated control would be rejected rc 3). Both are known
#     scope choices, safe because they reject rather than wave through.
gfc_anchor_conditional() {
  local file="$1" anchor="$2"
  # Implemented in awk (a single pass over the file, orders of magnitude faster
  # than a pure-bash while-loop over ~2700 lines, and re-run per in-file
  # manifest entry): a monotonic indent stack whose top is always the nearest
  # strictly-smaller-indent line — this line's structural encloser. The anchor
  # is passed via the environment (index() literal match), so it needs no
  # regex escaping. awk reads to EOF; it is not a live pipe writer, so there is
  # no SIGPIPE-under-pipefail surface.
  GFC_ANCHOR="$anchor" awk '
    function indent(s,   i){ i=match(s,/[^ \t]/); return (i==0)?length(s):i-1 }
    BEGIN{ anchor=ENVIRON["GFC_ANCHOR"]; sp=0; found=0; bad=0; badline=0 }
    {
      line=$0
      if (line ~ /^[ \t]*$/) next
      t=line; sub(/^[ \t]+/,"",t)
      if (t ~ /^#/) next
      ind=indent(line)
      while (sp>0 && stind[sp] >= ind) sp--
      top=(sp>0)?stline[sp]:""
      if (t ~ /^echo "(ok|FAIL):.*[Cc]ontrol/ && index(line, anchor)>0){
        found=1
        isc=0
        if (top ~ /(^|[ \t;])(if|elif|then|else)([ \t;]|$)/) {
          isc=1                                    # if/elif/then/else branch
        } else if (top ~ /[)][ \t]*$/) {
          # A line ending in ")" counts ONLY as a GENUINE case-pattern arm, not
          # any ")"-terminated line (AB#549 review BLOCKER: `x=$(bar)`,
          # `arr=(a b)`, `$((...))` end in ")" too and were false-accepted).
          # (b) its structural PARENT — the next-smaller-indent line — must be a
          # `case ... in` opener; (a) it must not be an assignment/array/arith
          # paren form. Both fail CLOSED (rc 3) when unmet.
          parent=(sp>1)?stline[sp-1]:""
          if (parent ~ /(^|[ \t;])case[ \t].*[ \t]in[ \t]*$/ && top !~ /=[ \t]*[($]/ && top !~ /[$][(][(]/) {
            isc=1
          }
        }
        if (!isc){ bad=1; badline=NR }
      }
      sp++; stind[sp]=ind; stline[sp]=line
    }
    END{
      if (!found) exit 2
      if (bad){ print badline; exit 3 }
      exit 0
    }
  ' "$file"
}
# gfc_rows <manifest-file> <callback> [args...] — THE reader of the
# falsification manifest. Every row that is not blank or a `#` comment is
# split on `|` and handed to `<callback> [args...] <gate-id> <status>
# <evidence> <anchor> <extra>` (stdin closed). gate_falsification_check and
# the AB#662 claim trace both read the manifest through this one function and
# judge a row with gfc_check_row, so the two can never disagree on what a
# valid covered row is. Returns 1 if any callback did, or if the manifest
# could not be read.
gfc_rows() {
  local __gfc_m="$1" __gfc_cb="$2" __gfc_rrc=0
  local gid mstatus evidence anchor extra
  shift 2
  while IFS='|' read -r gid mstatus evidence anchor extra; do
    case "$gid" in ''|'#'*) continue ;; esac
    "$__gfc_cb" "$@" "$gid" "$mstatus" "$evidence" "$anchor" "$extra" </dev/null || __gfc_rrc=1
  done < "$__gfc_m" || __gfc_rrc=1
  return "$__gfc_rrc"
}

# gfc_check_row <baseline-file> <gate-id> <status> <evidence> <anchor> <extra>
#   The verdict on ONE manifest row: prints its ok:/FAIL: line(s); returns 0
#   for a well-formed covered row whose anchor proves a real control (or an
#   allowlisted row backed by its reviewed baseline pair), 1 otherwise.
# shellcheck disable=SC2329  # invoked indirectly, as a gfc_rows callback
gfc_check_row() {
  local baseline_file="$1" gid="$2" mstatus="$3" evidence="$4" anchor="$5" extra="$6"
  local rc=0 title norm_title norm_anchor

  # S-F4: a covered/allowlisted line with an empty field (or a stray 5th
  # field from an extra '|') is malformed — grep -qF "" against anything
  # matches everything, so an empty anchor must never be treated as "found".
  if [ -z "$mstatus" ] || [ -z "$evidence" ] || [ -z "$anchor" ]; then
    echo "FAIL: $gid — manifest line has an empty status, evidence or anchor field"
    rc=1
    return 1
  fi
  if [ -n "$extra" ]; then
    echo "FAIL: $gid — manifest line has more than 4 fields (stray '|' in evidence or anchor?)"
    rc=1
    return 1
  fi

  title="$(gate_title "$gid")"
  case "$mstatus" in
    covered)
      # Self-header dodge: normalize both sides (lowercase; strip leading/
      # trailing '=' decoration and whitespace; collapse internal runs of
      # whitespace) and compare for EQUALITY, not loose substring
      # containment — containment alone false-positives on a hook whose
      # bare id (e.g. "session-context") legitimately appears as one word
      # inside a real, long, descriptive anchor sentence. What the dodge
      # actually looks like is the anchor BEING the gate's own
      # `== title ==` header line, or the bare title, verbatim (up to case
      # and `==` decoration) — not merely mentioning it.
      norm_title="$(printf '%s' "$title" | tr '[:upper:]' '[:lower:]' \
        | sed -E 's/^[=[:space:]]+//; s/[=[:space:]]+$//; s/[[:space:]]+/ /g')"
      norm_anchor="$(printf '%s' "$anchor" | tr '[:upper:]' '[:lower:]' \
        | sed -E 's/^[=[:space:]]+//; s/[=[:space:]]+$//; s/[[:space:]]+/ /g')"
      if [ "$norm_anchor" = "$norm_title" ]; then
        echo "FAIL: $gid — anchor '$anchor' IS the gate's own header/title text (up to case and '=='"
        echo "      decoration) — that is the self-header dodge (point evidence at this file, quote its"
        echo "      own == ... == line back as the anchor), not a control. Point at a real assertion."
        rc=1
      elif [ "${#anchor}" -lt "$MIN_ANCHOR_LEN" ]; then
        echo "FAIL: $gid — anchor '$anchor' is shorter than $MIN_ANCHOR_LEN chars — too generic to"
        echo "      prove this control, specifically, ran (a short prefix like 'ok:' matches every"
        echo "      control-assertion line in the file)"
        rc=1
      elif [ ! -f "$evidence" ]; then
        echo "FAIL: $gid — manifest evidence file '$evidence' does not exist"
        rc=1
      elif [ "$evidence" = "scripts/validate-config.sh" ]; then
        # In-file self-test (classify_hook_cmd / bash-3.2 / this
        # meta-check's own recursive controls): the anchor must sit on a
        # line that IS an executed ok:/FAIL: control assertion, not prose
        # or a section header that merely mentions it.
        #
        # AB#544 review round 4 (CI-red root cause): this USED to be
        # `grep ... "$evidence" | grep -qF -- "$anchor"`. Under `set -o
        # pipefail` (line 34), that is a live race, not a static check:
        # `grep -q` exits the INSTANT it finds a match — often before the
        # first grep has finished writing its remaining candidate lines —
        # closing its read end and SIGPIPEing the writer. pipefail then
        # reports the PIPELINE's exit status as the writer's 141 (128+
        # SIGPIPE), not the reader's real (successful) 0, so the `if`
        # spuriously takes the FAIL branch despite the anchor genuinely
        # being present. This is scheduler-timing-dependent: invisible at
        # low concurrency, reproduced here with ~1-12 spurious failures per
        # 60-80 concurrent `validate-config.sh` runs in a Linux container
        # (0/60 on macOS — CPU scheduling variance is the trigger, hence
        # DIFFERENT self-referential gate ids flake on different runs, all
        # through this one shared code path). Root-caused via targeted
        # instrumentation that captured the pipeline's per-stage exit
        # codes live (g1rc=0, g2rc=141) and confirmed a same-shell retry of
        # the identical comparison immediately succeeded (rc=0) — i.e. the
        # data was always correct; only the SIGPIPE-vs-pipefail interaction
        # was wrong. Fixed at the root: no pipe into an early-exiting
        # reader at all. Capture the candidate lines with command
        # substitution (bash itself reads that to EOF — it does not exit
        # early, so it cannot be a live pipe writer that gets SIGPIPEd),
        # then test containment with bash's own `[[ … == *…* ]]` — no
        # subprocess, no pipe, no SIGPIPE surface, deterministic under any
        # concurrency.
        #
        # AB#549: "on a control line" is necessary but not sufficient — an
        # UNCONDITIONAL `echo "ok: ... control"` (one outside any if/elif/
        # else branch) would satisfy the old substring test while proving
        # nothing (it prints regardless of outcome). gfc_anchor_conditional
        # therefore also requires the anchored control line to sit inside a
        # conditional branch; rc 3 is the unconditional-echo dodge, rc 2 is
        # the older not-a-control case.
        local __gfc_badline __gfc_rc
        __gfc_badline="$(gfc_anchor_conditional "$evidence" "$anchor")"
        __gfc_rc=$?
        if [ "$__gfc_rc" -eq 0 ]; then
          echo "ok:   $gid — covered ($evidence: $anchor)"
        elif [ "$__gfc_rc" -eq 2 ]; then
          echo "FAIL: $gid — anchor is not on an executed ok:/FAIL: control-assertion line in"
          echo "      $evidence: $anchor"
          rc=1
        else
          echo "FAIL: $gid — anchor is on an UNCONDITIONAL ok:/FAIL: line ($evidence:$__gfc_badline) that"
          echo "      runs regardless of outcome — an unconditional echo proves nothing. A control"
          echo "      assertion must sit inside an if/elif/else branch. Anchor: $anchor"
          rc=1
        fi
      else
        # A bats-based control: the anchor must be the test's own name (a
        # line containing '@test "'), and that test must carry an
        # '@falsifies <gate-id>' tag within the 3 lines above it.
        #
        # Same SIGPIPE-under-pipefail race as above (round 4): the old form
        # piped `grep -nF ... | grep -F ... | head -1 | cut -d: -f1`, and
        # `head -1` exits after its first line exactly the same way `grep
        # -q` does — capture first, then do containment/extraction in pure
        # bash so no stage can be SIGPIPEd by an early-exiting reader.
        local test_line=""
        local __gfc_test_lines __gfc_line
        __gfc_test_lines="$(grep -nF -- '@test "' "$evidence" 2>/dev/null || true)"
        while IFS= read -r __gfc_line; do
          [ -n "$__gfc_line" ] || continue
          if [[ "$__gfc_line" == *"$anchor"* ]]; then
            test_line="${__gfc_line%%:*}"
            break
          fi
        done <<<"$__gfc_test_lines"
        if [ -z "$test_line" ]; then
          echo "FAIL: $gid — no @test line in $evidence matches anchor: $anchor"
          rc=1
        elif [ "$test_line" -le 3 ]; then
          echo "FAIL: $gid — @test at $evidence:$test_line has no room above it for an @falsifies tag"
          rc=1
        else
          local __gfc_tag_window
          __gfc_tag_window="$(sed -n "$((test_line - 3)),$((test_line - 1))p" "$evidence" 2>/dev/null || true)"
          if [[ "$__gfc_tag_window" == *"@falsifies $gid"* ]]; then
            echo "ok:   $gid — covered ($evidence:$test_line, @falsifies tag present: $anchor)"
          else
            echo "FAIL: $gid — @test at $evidence:$test_line has no '@falsifies $gid' tag in the 3 lines"
            echo "      above it — a test name matching the anchor is not enough; the tag states its"
            echo "      falsification purpose in a form this check can verify"
            rc=1
          fi
        fi
      fi
      ;;
    allowlisted)
      case "$evidence" in
        AB\#[0-9]*)
          if grep -qF -- "${gid}|${evidence}" "$baseline_file" 2>/dev/null; then
            echo "ok:   $gid — allowlisted, back-fill $evidence (reviewed baseline entry)"
          else
            echo "FAIL: $gid — allowlisted to $evidence, but '$gid|$evidence' is not a reviewed baseline entry"
            echo "      in $baseline_file. A new allowlist exemption is a conscious, reviewed act: add"
            echo "      that exact line to the baseline in the same change, not just the manifest — a"
            echo "      same-commit allowlist with a fabricated work-item id must not pass by default."
            rc=1
          fi
          ;;
        *) echo "FAIL: $gid — allowlisted without a work-item id (got '$evidence')"; rc=1 ;;
      esac
      ;;
    *)
      echo "FAIL: $gid — manifest status '$mstatus' is neither 'covered' nor 'allowlisted'"
      rc=1
      ;;
  esac
  return "$rc"
}

# gate_falsification_check <gates-file> <manifest-file> <baseline-file>
#   <gates-file>    newline-separated gate ids to require coverage for
#   <manifest-file> the pipe-separated manifest (see its header for format)
#   <baseline-file> the reviewed baseline/ledger of allowlisted <gate-id>|<AB#>
#                   pairs (see its header)
#
# THE SINGLE SOURCE OF TRUTH for "is this set of gates fully, honestly
# covered by this manifest", used by BOTH the real check below AND its own
# recursive negative controls. A control that re-implements this logic
# inline instead of calling the real function can stay green after the real
# function regresses — that is the exact AB#535 shape, and sharing one
# function forecloses it here too.
#
# Prints ok:/FAIL: lines to stdout; returns 0 only if every discovered gate
# has at least one well-formed manifest entry (a gate id may carry several, one
# per distinct enforced behavior — AB#596 — but no duplicate (id, anchor) pair),
# every 'covered' entry's anchor
# is a real, specific, executed control assertion (not a header quote, not a
# generic prefix), every 'allowlisted' entry is a reviewed baseline pair, and
# the baseline carries no stale pairs. Returns 1 otherwise.
gate_falsification_check() {
  local gates_file="$1" manifest_file="$2" baseline_file="$3"
  local rc=0
  local gid

  if [ ! -f "$manifest_file" ]; then
    echo "FAIL: falsification manifest '$manifest_file' not found"
    return 1
  fi
  if [ ! -f "$baseline_file" ]; then
    echo "FAIL: falsification baseline/ledger '$baseline_file' not found"
    return 1
  fi

  gfc_rows "$manifest_file" gfc_check_row "$baseline_file" || rc=1

  # A gate id may carry MORE THAN ONE anchor — one per distinct enforced
  # behavior (AB#596): e.g. hook:gate-tracked-edit denies both a context-less
  # edit AND a wrong-writer edit, each with its own falsification test, so it
  # needs two lines. What is still a lie is a duplicate (gate id, anchor) PAIR:
  # the second adds no new falsification and silently shadows the first. Key the
  # duplicate check on id+anchor (fields 1 and 4), not on id alone.
  local dupes
  dupes="$(grep -v '^[[:space:]]*#' "$manifest_file" | grep -v '^[[:space:]]*$' \
    | awk -F'|' 'NF >= 4 { print $1 "|" $4 }' | LC_ALL=C sort | LC_ALL=C uniq -d)"
  if [ -n "$dupes" ]; then
    while IFS= read -r d; do
      [ -n "$d" ] && echo "FAIL: duplicate (gate id, anchor) pair in $manifest_file: '$d'"
    done <<<"$dupes"
    rc=1
  fi

  # Every gate this run discovered must appear in the manifest at least once
  # (a gate may have several anchors, AB#596), and every manifest entry must
  # name a gate that still exists — the same two-sided discipline the board- and
  # forge-port access allowlists already use above (an unmatched allowlist entry
  # is itself a failure). Comparison is over the DISTINCT id set (sort -u), so
  # multiple anchors for one id neither hide a missing gate nor invent one.
  local manifest_ids discovered_ids
  manifest_ids="$(grep -v '^[[:space:]]*#' "$manifest_file" | grep -v '^[[:space:]]*$' \
    | cut -d'|' -f1 | LC_ALL=C sort -u)"
  discovered_ids="$(LC_ALL=C sort -u "$gates_file")"

  while IFS= read -r gid; do
    [ -n "$gid" ] || continue
    echo "FAIL: gate '$gid' has no entry in $manifest_file — neither covered nor allowlisted"
    rc=1
  done < <(comm -23 <(printf '%s\n' "$discovered_ids") <(printf '%s\n' "$manifest_ids"))

  while IFS= read -r gid; do
    [ -n "$gid" ] || continue
    echo "FAIL: $manifest_file names gate '$gid', which no longer exists — delete the entry"
    rc=1
  done < <(comm -13 <(printf '%s\n' "$discovered_ids") <(printf '%s\n' "$manifest_ids"))

  # B2 ratchet, the other direction: a baseline pair whose gate is no longer
  # allowlisted (covered now, or the gate is gone) is stale. The baseline
  # must shrink in step with the manifest, or it becomes a second place a
  # dead exemption can hide.
  local allowlisted_pairs baseline_pairs
  allowlisted_pairs="$(grep -v '^[[:space:]]*#' "$manifest_file" | grep -v '^[[:space:]]*$' \
    | awk -F'|' '$2 == "allowlisted" { print $1 "|" $3 }' | LC_ALL=C sort -u)"
  baseline_pairs="$(grep -v '^[[:space:]]*#' "$baseline_file" | grep -v '^[[:space:]]*$' | LC_ALL=C sort -u)"
  while IFS= read -r pair; do
    [ -n "$pair" ] || continue
    echo "FAIL: $baseline_file entry '$pair' is stale — that gate is no longer allowlisted there"
    echo "      (covered now, or removed); delete the baseline line"
    rc=1
  done < <(comm -13 <(printf '%s\n' "$allowlisted_pairs") <(printf '%s\n' "$baseline_pairs"))

  return "$rc"
}

# Discover today's real gates: every home/hooks/*.sh except the two libraries
# (lib.sh, and jq-neutral.sh of AB#1054), the real
# git hooks (scripts/git-hooks/* — a different mechanism
# than the home/hooks/ Claude Code hooks, but the same class of trust-boundary
# enforcement: AB#523's gitleaks backstop), and every named `== ... ==`
# section in THIS script (VC_SECTIONS, read once at the top) — grepped from its own source with a
# WHITESPACE-TOLERANT anchor (a prior `^echo "== .* =="$` pattern silently
# missed 4 indented sections inside the board-port contract's else-branch:
# validate-config.sh's own "adapter declarations" and "operation set" checks
# were invisible to this gate) — so a new section that ships without a
# manifest line fails this gate the same run it was added — and every drain
# check script tagged `# @enforcement-gate` (see below).
real_gates="$(mktemp "${TMPDIR:-/tmp}/validate-config-real-gates.XXXXXX")"
find home/hooks -name '*.sh' ! -name 'lib.sh' ! -name 'jq-neutral.sh' -exec basename {} .sh \; \
  | sed 's/^/hook:/' >>"$real_gates"
for _git_hook in scripts/git-hooks/*; do
  [ -f "$_git_hook" ] && echo "hook:git-${_git_hook##*/}" >>"$real_gates"
done
sed -n 's/^\(..*\)$/section:\1/p' <<<"$VC_SECTIONS" >>"$real_gates"
# AB#984: a drain check script (scripts/drain/check-*.sh) that carries a
# `# @enforcement-gate` line is a gate too, as script:<name>. Opt-in, not every
# check-*.sh: check-scope.sh, check-spec-pass.sh and check-batch-belongs.sh
# have tests but none tagged `@falsifies script:<name>`, so discovering them
# all would fail this gate on scripts this change does not touch. The tag
# cannot be dropped quietly: a row whose script lost its tag fails below as a
# gate "which no longer exists".
for _gfc_script in scripts/drain/check-*.sh; do
  [ -f "$_gfc_script" ] || continue
  if grep -qE '^# @enforcement-gate[[:space:]]*$' "$_gfc_script"; then
    printf 'script:%s\n' "$(basename "$_gfc_script" .sh)" >>"$real_gates"
  fi
done

if gfc_out="$(gate_falsification_check "$real_gates" "$FALSIFICATION_MANIFEST" "$FALSIFICATION_BASELINE")"; then
  covered_n="$(printf '%s\n' "$gfc_out" | grep -c '^ok:.*— covered')"
  allow_n="$(printf '%s\n' "$gfc_out" | grep -c '^ok:.*— allowlisted')"
  printf '%s\n' "$gfc_out"
  echo "ok:   every discovered gate ($covered_n covered, $allow_n allowlisted) has a falsification-manifest entry"
else
  printf '%s\n' "$gfc_out"
  fail=1
fi
rm -f "$real_gates"

# Recursive negative controls (REQ-543 requires the meta-check to falsify
# itself too; S-F5: one fixture per failure ARM, not just one — a regression
# that made any single arm always pass would sail through with only one
# control here). Each fixture is a SYNTHETIC gates/manifest/baseline triple
# gate_falsification_check must reject, for the SPECIFIC stated reason.
meta_fixture_all_ok=1
meta_fixture_check() {
  local desc="$1" gates_content="$2" manifest_content="$3" baseline_content="$4" want="$5"
  local gf mf bf out
  gf="$(mktemp "${TMPDIR:-/tmp}/validate-config.XXXXXX")"; mf="$(mktemp "${TMPDIR:-/tmp}/validate-config.XXXXXX")"; bf="$(mktemp "${TMPDIR:-/tmp}/validate-config.XXXXXX")"
  printf '%s' "$gates_content" >"$gf"
  printf '%s' "$manifest_content" >"$mf"
  printf '%s' "$baseline_content" >"$bf"
  if out="$(gate_falsification_check "$gf" "$mf" "$bf")"; then
    echo "FAIL: recursive negative control ($desc) did not fire — a bad fixture was accepted"
    fail=1
    meta_fixture_all_ok=0
  elif grep -qF -- "$want" <<<"$out"; then
    echo "ok:   recursive negative control ($desc) — fired for the right reason"
  else
    echo "FAIL: recursive negative control ($desc) fired, but not for the expected reason:"
    printf '%s\n' "$out" | sed 's/^/      /'
    fail=1
    meta_fixture_all_ok=0
  fi
  rm -f "$gf" "$mf" "$bf"
}

# meta_direct_check <desc> <gates-file> <manifest-file> <baseline-file> <want>
# AB#549: for arms whose fixture is a FILE PATH itself (a missing manifest or
# baseline), where meta_fixture_check's always-materialize-content model does
# not apply. Rolls into the same meta_fixture_all_ok summary as the content
# fixtures.
meta_direct_check() {
  local desc="$1" gf="$2" mf="$3" bf="$4" want="$5" out
  if out="$(gate_falsification_check "$gf" "$mf" "$bf")"; then
    echo "FAIL: recursive negative control ($desc) did not fire — a bad input was accepted"
    fail=1
    meta_fixture_all_ok=0
  elif grep -qF -- "$want" <<<"$out"; then
    echo "ok:   recursive negative control ($desc) — fired for the right reason"
  else
    echo "FAIL: recursive negative control ($desc) fired, but not for the expected reason:"
    printf '%s\n' "$out" | sed 's/^/      /'
    fail=1
    meta_fixture_all_ok=0
  fi
}

meta_fixture_check "orphan gate" \
  "section:fixture gate with no control
" \
  "# fixture manifest deliberately omits the gate above
" \
  "# empty baseline
" \
  "has no entry in"

meta_fixture_check "self-header dodge" \
  "section:a very long fixture gate title for the self header test
" \
  "section:a very long fixture gate title for the self header test|covered|scripts/validate-config.sh|a very long fixture gate title for the self header test
" \
  "# empty baseline
" \
  "self-header dodge"

meta_fixture_check "dead manifest entry" \
  "" \
  "section:a gate that does not exist|allowlisted|AB#1|debt fixture, not a real allowlist
" \
  "section:a gate that does not exist|AB#1
" \
  "which no longer exists"

meta_fixture_check "allowlisted without a reviewed baseline entry" \
  "section:brand new gate
" \
  "section:brand new gate|allowlisted|AB#99999|fabricated exemption, no baseline line
" \
  "# empty baseline — deliberately missing the AB#99999 pair above
" \
  "not a reviewed baseline entry"

# AB#596: a repeated (gate id, anchor) PAIR is still a lie (a silent shadow),
# even though repeating a gate id with DISTINCT anchors is now allowed.
meta_fixture_check "duplicate (id, anchor) pair" \
  "" \
  "section:dup fixture|allowlisted|AB#1|identical anchor twice
section:dup fixture|allowlisted|AB#1|identical anchor twice
" \
  "section:dup fixture|AB#1
" \
  "duplicate (gate id, anchor) pair"

# --- AB#549: self-controls for the meta-check arms that previously had none.
# Each feeds gate_falsification_check a crafted bad fixture that must trip one
# SPECIFIC arm (mirroring the five fixtures above), so a regression deleting
# that arm is caught by the recursion — not only exercised on its success path.

meta_fixture_check "empty manifest field (S-F4)" \
  "section:empty-field fixture
" \
  "section:empty-field fixture|covered||anchor whose evidence field is empty
" \
  "" \
  "empty status, evidence or anchor field"

meta_fixture_check "more than four fields" \
  "section:extra-field fixture
" \
  "section:extra-field fixture|covered|scripts/validate-config.sh|a sufficiently long anchor here|stray fifth field
" \
  "" \
  "more than 4 fields"

meta_fixture_check "anchor shorter than MIN_ANCHOR_LEN" \
  "section:min-anchor fixture
" \
  "section:min-anchor fixture|covered|scripts/validate-config.sh|short
" \
  "" \
  "shorter than"

meta_fixture_check "covered evidence file missing" \
  "section:evidence-missing fixture
" \
  "section:evidence-missing fixture|covered|scripts/does-not-exist-549.sh|a sufficiently long anchor string here
" \
  "" \
  "does not exist"

meta_fixture_check "in-file anchor not on a control line" \
  "section:not-a-control fixture
" \
  "section:not-a-control fixture|covered|scripts/validate-config.sh|deliberately-absent-anchor-abc123 on no executed control line
" \
  "" \
  "anchor is not on an executed"

meta_fixture_check "allowlisted without a work-item id" \
  "section:no-wi fixture
" \
  "section:no-wi fixture|allowlisted|notanabid|allowlist with no AB number
" \
  "" \
  "allowlisted without a work-item id"

meta_fixture_check "unknown manifest status" \
  "section:bad-status fixture
" \
  "section:bad-status fixture|bogus|scripts/validate-config.sh|a sufficiently long anchor string here
" \
  "" \
  "is neither 'covered' nor 'allowlisted'"

meta_fixture_check "stale baseline pair (comm -13)" \
  "" \
  "# fixture manifest declares no allowlisted entries
" \
  "section:stale-baseline fixture|AB#1
" \
  "is stale — that gate is no longer allowlisted"

# The three bats-evidence arms need a real file on disk that is NOT
# scripts/validate-config.sh (that literal path routes to the in-file branch).
# Sandbox them in an mktemp dir, entirely outside the scanned tree (home/**,
# scripts/**, tests/**), so a concurrent `bats --jobs` run can never observe
# them (the AB#544 raced-fixture lesson).
_gfc_bats_dir="$(mktemp -d "${TMPDIR:-/tmp}/gfc-bats-549.XXXXXX")"
printf '@test "an unrelated fixture test name" {\n}\n' >"$_gfc_bats_dir/nomatch.bats"
meta_fixture_check "bats anchor matches no @test name" \
  "section:bats-nomatch fixture
" \
  "section:bats-nomatch fixture|covered|$_gfc_bats_dir/nomatch.bats|anchor that matches no test name in the fixture
" \
  "" \
  "no @test line in"
printf '@test "bats no-room fixture test name here" {\n}\n' >"$_gfc_bats_dir/noroom.bats"
meta_fixture_check "bats @test has no room above for a tag" \
  "section:bats-noroom fixture
" \
  "section:bats-noroom fixture|covered|$_gfc_bats_dir/noroom.bats|bats no-room fixture test name here
" \
  "" \
  "no room above it"
printf '# a\n# b\n# c\n@test "bats missing-tag fixture test name here" {\n}\n' >"$_gfc_bats_dir/notag.bats"
meta_fixture_check "bats @test missing its @falsifies tag" \
  "section:bats-notag fixture
" \
  "section:bats-notag fixture|covered|$_gfc_bats_dir/notag.bats|bats missing-tag fixture test name here
" \
  "" \
  "has no '@falsifies"
rm -rf "$_gfc_bats_dir"

# Two arms fire on a MISSING input FILE, not a malformed line — the fixture is
# the absent path itself, so they go through meta_direct_check.
_gfc_dir_ok="$(mktemp -d "${TMPDIR:-/tmp}/gfc-dir-549.XXXXXX")"
: >"$_gfc_dir_ok/gates"
printf '# no allowlisted entries\n' >"$_gfc_dir_ok/manifest"
: >"$_gfc_dir_ok/baseline"
meta_direct_check "manifest file absent" \
  "$_gfc_dir_ok/gates" "$_gfc_dir_ok/no-such-manifest" "$_gfc_dir_ok/baseline" \
  "falsification manifest"
meta_direct_check "baseline file absent" \
  "$_gfc_dir_ok/gates" "$_gfc_dir_ok/manifest" "$_gfc_dir_ok/no-such-baseline" \
  "baseline/ledger"
rm -rf "$_gfc_dir_ok"

# This gate section is itself listed as `covered` in
# tests/gate-falsification.manifest, so its own coverage must satisfy the
# same rule it enforces: the anchor must land on a literal, executed
# ok:/FAIL: control-assertion line — not on the meta_fixture_check /
# meta_direct_check CALLS above (those are parameterized; "the orphan-gate
# fixture ran" is not literal source text anywhere) but on this single line
# that summarizes whether every arm above actually fired for its stated
# reason. AB#549: it must ALSO sit inside a conditional branch (it does — this
# `if`), the very rule the in-file check now enforces.
if [ "$meta_fixture_all_ok" -eq 1 ]; then
  echo "ok:   negative control — every recursive self-control fixture of the falsification meta-check (one per failure arm) fired for its stated reason"
else
  echo "FAIL: negative control — at least one recursive self-control fixture of the falsification meta-check did not fire for its stated reason (see above)"
fi

# AB#549: the NEW conditional-narrowing enforcement (gfc_anchor_conditional)
# carries its OWN falsification control, red-before/green-after. It cannot be
# reached through a synthetic manifest fixture: the in-file branch is hard-keyed
# to the literal path scripts/validate-config.sh (any other evidence path routes
# to the bats branch), and this file by construction contains NO unconditional
# control echo to aim a fixture at. So the helper is exercised DIRECTLY — an
# unconditional `echo "ok: ... control"` fixture must be REJECTED (rc 3); a
# conditional one, and a live in-file anchor from this very file, must be
# ACCEPTED (rc 0). Fixtures live in an mktemp dir, never under the scanned tree,
# so a concurrent `bats --jobs` run cannot see them. (Full dynamic closure —
# mutate a real referenced control against a live gate and assert it goes red —
# remains the documented follow-up; this narrowing is the interim step.)
_cn_dir="$(mktemp -d "${TMPDIR:-/tmp}/gfc-cn-549.XXXXXX")"
# Rejected (rc 3): a bare unconditional echo, AND — the AB#549 review BLOCKER —
# an unconditional echo whose lower-indent predecessor merely ENDS in ")":
# a `$(...)` command substitution and an `arr=(...)` array literal. Before the
# fix these three false-passed at rc 0.
printf 'echo "ok: fake unconditional control line for the narrowing check"\n' >"$_cn_dir/uncond.sh"
# shellcheck disable=SC2016 # literal fixture: the $(...) is the bypass shape under test, not an expansion
printf 'x=$(bar_helper)\n  echo "ok: cmdsub-prefixed unconditional control line for the narrowing check"\n' >"$_cn_dir/cmdsub.sh"
printf 'arr=(one two three)\n  echo "ok: array-prefixed unconditional control line for the narrowing check"\n' >"$_cn_dir/array.sh"
# Accepted (rc 0): an if-branch, a GENUINE case-pattern arm (proving the fix did
# not simply delete case support), and a live in-file anchor from this file.
printf 'if true; then\n  echo "ok: a real conditional control line for the narrowing check"\nfi\n' >"$_cn_dir/cond.sh"
# shellcheck disable=SC2016 # literal fixture: the $x is fixture source text, never meant to expand
printf 'case "$x" in\n  yes)\n    echo "ok: a genuine case-arm control line for the narrowing check"\n    ;;\nesac\n' >"$_cn_dir/casearm.sh"
gfc_anchor_conditional "$_cn_dir/uncond.sh" "fake unconditional control line for the narrowing check" >/dev/null
_cn_uncond_rc=$?
gfc_anchor_conditional "$_cn_dir/cmdsub.sh" "cmdsub-prefixed unconditional control line for the narrowing check" >/dev/null
_cn_cmdsub_rc=$?
gfc_anchor_conditional "$_cn_dir/array.sh" "array-prefixed unconditional control line for the narrowing check" >/dev/null
_cn_array_rc=$?
gfc_anchor_conditional "$_cn_dir/cond.sh" "a real conditional control line for the narrowing check" >/dev/null
_cn_cond_rc=$?
gfc_anchor_conditional "$_cn_dir/casearm.sh" "a genuine case-arm control line for the narrowing check" >/dev/null
_cn_case_rc=$?
gfc_anchor_conditional "scripts/validate-config.sh" "jq_available reports jq missing" >/dev/null
_cn_real_rc=$?
rm -rf "$_cn_dir"
if [ "$_cn_uncond_rc" -eq 3 ] && [ "$_cn_cmdsub_rc" -eq 3 ] && [ "$_cn_array_rc" -eq 3 ] \
  && [ "$_cn_cond_rc" -eq 0 ] && [ "$_cn_case_rc" -eq 0 ] && [ "$_cn_real_rc" -eq 0 ]; then
  echo "ok:   conditional-narrowing control — unconditional in-file control echoes (bare, command-substitution-prefixed, array-prefixed) are rejected (rc 3) while an if-branch, a genuine case-arm, and a live in-file anchor are accepted (rc 0)"
else
  echo "FAIL: conditional-narrowing control — expected reject 3/3/3 (bare/cmdsub/array) and accept 0/0/0 (if/case/real), got $_cn_uncond_rc/$_cn_cmdsub_rc/$_cn_array_rc and $_cn_cond_rc/$_cn_case_rc/$_cn_real_rc"
  fail=1
fi

# AB#596 (the capability, not just the guard): a gate id may carry MULTIPLE
# DISTINCT anchors and they are ACCEPTED. hook:gate-tracked-edit registers
# several (the context-less deny, the wrong-writer deny, the override-file deny
# of AB#698), so the real run above must report one accepted 'covered' line for
# EACH of its manifest lines — and there must be more than one.
_gte_covered="$(printf '%s\n' "$gfc_out" | grep -c 'ok:.*hook:gate-tracked-edit — covered')"
_gte_listed="$(grep -c '^hook:gate-tracked-edit|covered|' tests/gate-falsification.manifest)"
if [ "$_gte_listed" -ge 2 ] && [ "$_gte_covered" -eq "$_gte_listed" ]; then
  echo "ok:   positive control — hook:gate-tracked-edit carries $_gte_covered accepted falsification anchors (multi-anchor per gate id)"
else
  echo "FAIL: positive control — expected $_gte_listed (>= 2) accepted anchors for hook:gate-tracked-edit, found $_gte_covered"
  fail=1
fi

# -----------------------------------------------------------------------------
# AB#662: docs/security.md promises to describe each control "at the strength
# the shipped default actually enforces". A promise in prose decays the way
# every other convention here did — a new heading reads as a shipped control,
# a label drifts from "(partially implemented)" to "(implemented)" — so the
# claims are traced at HEADING level (never by scanning sentence wording) to
# docs/security-claims.manifest, whose header defines the row format, the four
# statuses and the @baseline lines. This section runs after the REQ-543 one
# because it judges `section:` evidence with that section's manifest reader.
#
# SCOPE: every heading of the document after its `# ` title, to EOF, except an
# explicit exemption list — the first `## Incident response…` section with its
# children (it ends at the next heading of level 1 or 2) and the first
# `## Related` heading. A `##` after them is back in scope. An exempt heading
# (or the title) must carry no claim anchor and no status word.
#
# STRICT SUBSET, NOT A MARKDOWN PARSER. Rather than emulate CommonMark (two
# review rounds found a new heading shape the emulation missed each time), the
# gate accepts only a subset of Markdown that docs/security.md already fits,
# and FAILS on anything outside it. It is deliberately stricter than GitHub:
#   - bytes: no NUL byte (counted in bash before awk runs, since awk cuts a
#     line at a NUL and would never see what follows it), no TAB, no CR (so
#     no CRLF), no other ASCII control character anywhere in the document,
#     and no UTF-8 byte-order mark at its start (a renderer that skips the BOM
#     reads line 1 as a heading the gate would not) — a tab's width decides
#     what is a heading;
#   - headings: the only heading is an ATX heading at COLUMN 0 (`#`..`######`
#     then a space or end of line). Each line outside a fence is stripped of
#     container prefixes in one loop — any mix and order of leading spaces,
#     `>` markers, list markers (`-`, `*`, `+`, `N.`, `N)`) and a footnote
#     prefix `[^x]:`, until nothing more strips; if what is left still looks
#     like an ATX heading, the line FAILS as a heading that is not at column 0;
#   - blank lines: a line is blank only if it holds only spaces. A line of
#     nothing but spaces and `>` is not blank (it does not FAIL by itself,
#     but a line of dashes under it does). A line that holds only container
#     markers — an empty list item (`*`, `+`, `N.`, `N)`, also after `>` or
#     spaces) or a bare footnote prefix `[^x]:` — FAILS: CommonMark reads it as paragraph text, not as a
#     blank line, so a line of dashes under it would be a heading underline;
#   - setext: a line of `=` (after the same stripping) FAILS; a line of only
#     `-` (after leading spaces and `>`, ignoring inner spaces) passes when the
#     line above it is blank as defined above (a thematic break, or with fewer
#     than three dashes an empty list item), and otherwise FAILS as a setext
#     underline. No paragraph text is kept, so the cost is linear in the
#     document — except for one line holding a long chain of footnote
#     prefixes, which strip() removes one copy at a time (see its breadcrumb);
#   - raw HTML: outside a fence, a line whose stripped remainder starts with
#     `<` FAILS unless it is a one-line `<!-- … -->` comment (a claim anchor is
#     one); `<h1`..`<h6` (any case) FAILS anywhere on a line outside a fence;
#   - fences: a fence opens on ``` or ~~~ at 0-3 spaces of indent with no
#     container prefix on that line (a ``` whose info string holds a backtick
#     is inline code, not a fence, as in CommonMark). Inside it, a line
#     indented less than the opener FAILS (did a list item end?); a closing
#     run (same character, at least as long, nothing after it) at 0-3 spaces
#     closes it, and one at 4+ spaces FAILS; a fence still open at EOF FAILS.
#     A fence marker after a container prefix (`> ```, `- ```) FAILS, and so
#     does a fence marker indented 4+ spaces outside a fence: inside a list
#     item it can open a real fence the gate would not track.
#     Known false FAILs on legal Markdown, kept because they fail closed: a
#     top-level fence opened at 1-3 spaces with less-indented content; any
#     fence marker indented 4+ spaces (a fence nested in a list item, or a
#     line of an indented code block); a spaced thematic break `* * *` (read
#     as an empty list item); and a quoted thematic break after a `>`-only
#     line (`> foo`, `>`, `> ---`), since a `>`-only line is not blank.
#
# THIS SECTION FAILS ON:
#   - anything outside the subset above;
#   - an in-scope heading without `<!-- claim: <id> -->` on the next line, a
#     claim anchor anywhere else (stray) or under an exempt heading;
#   - an anchor with no manifest row, a row with no anchor, a duplicate id, a
#     malformed row, an unknown status;
#   - a row whose status differs from its entry in the reviewed @baseline
#     lines (`@baseline <status>=<id>,<id>…`, one or more per status), a row
#     missing from them, or an @baseline id with no row — the ratchet is per
#     id, so even a swap that leaves every count unchanged fails until the
#     @baseline lines are edited in the same diff;
#   - an enforced/partial row with no evidence, an enforced row with no `.bats`
#     or `section:` item, or any evidence item that does not hold up: a path
#     must be canonical and repo-relative (no `/`, `.`, `..` or empty
#     segment), git-tracked, a regular file, with no symlink at any segment
#     (so it resolves under the repo root), and not docs/security.md, the
#     manifest or any Markdown file (prose is not evidence); a cited `.bats`
#     file must not read docs/security.md or the manifest (a doc-grep test is
#     not evidence); a `section:<name>` must be a real section of THIS script
#     (VC_SECTIONS) whose code does not read docs/security.md or the manifest
#     (this trace is one such section: it cannot evidence itself), with a
#     `section:<name>|covered|` row in tests/gate-falsification.manifest that
#     the REQ-543 reader (gfc_rows + gfc_check_row) accepts as valid;
#   - a heading (in scope, exempt or the title) that holds any of the
#     characters < > [ ] & \ ` * _ ~ ! $ — inline markup (HTML tags and
#     comments, links and their titles, reference links, images such as a
#     status badge, entities, escapes, emphasis, code spans, inline math)
#     can hide a status word or render one the plain text does not hold, so
#     a heading uses none;
#   - a heading whose status words disagree with its row. A heading that holds
#     a non-ASCII character (beyond en/em dashes, curly quotes, ellipsis,
#     arrows and middle dots) FAILS, because a homoglyph or an invisible
#     character could hide a status word. Status
#     words are then matched ANYWHERE in the heading, as whole words,
#     case-insensitive: enforced / enforces / enforcing / implemented /
#     shipped / ships / active / live / complete / completed / enabled /
#     deployed / operational / "in place" / "in force" / "in effect" ⇒
#     enforced; partial / partially / partly ⇒ partial (it absorbs a following
#     enforced word: "partially implemented" is one label); aspirational;
#     deferred. A negation (not, never, no, non, nor, none, neither, n't)
#     before a status word, or a negated status word (unimplemented,
#     non-enforced, inactive, incomplete, disabled…), FAILS as ambiguous, and
#     so does a heading that names two statuses. A heading with no status word
#     may carry any status.
# What it does NOT prove: that an evidence file actually tests the claim, or
# that a `.bats` file or section which builds the doc's path at run time is
# not a doc grep. It proves the claim names something real that was reviewed
# into the manifest; the reviewer still judges the fit. Paths are read from
# fixed repo-relative locations (no env override): the tests exercise it on a
# sandboxed copy of the tree.
# -----------------------------------------------------------------------------
echo "== security.md claims trace to evidence (AB#662) =="
sct_doc="docs/security.md"
sct_manifest="docs/security-claims.manifest"
sct_gfm="tests/gate-falsification.manifest"
sct_self="scripts/validate-config.sh"
sct_fail=0
sct_nl=$'\n'
# sct_in NEEDLE LIST — NEEDLE is a whole line of the newline-separated LIST.
# Pure bash (no fork, no pipe into an early-exit reader — the AB#544 shape).
sct_in() { case "$sct_nl$2$sct_nl" in *"$sct_nl$1$sct_nl"*) return 0 ;; esac; return 1; }
# sct_cov_row — a gfc_rows callback: print the section name of each covered
# row, for a section the claims cite, that gfc_check_row accepts.
# shellcheck disable=SC2329  # invoked indirectly, as a gfc_rows callback
sct_cov_row() {
  case "$1" in section:*) ;; *) return 0 ;; esac
  [ "$2" = covered ] || return 0
  sct_in "${1#section:}" "$sct_cited" || return 0
  # DEFERRED: AB#858 (SR-18, CR26)
  if gfc_check_row "$FALSIFICATION_BASELINE" "$@" >/dev/null; then
    printf '%s\n' "${1#section:}"
  fi
  return 0
}
# NUL bytes are counted here, before awk: awk cuts a line at a NUL, so text
# after one would never be judged. `tr -dc` keeps only the NULs and `wc -c`
# reads to the end (no reader that exits early, so no SIGPIPE); with pipefail
# a failure of either one fails the assignment.
sct_nuls=""
if [ -f "$sct_doc" ]; then
  sct_nuls="$(LC_ALL=C tr -dc '\000' <"$sct_doc" | wc -c)" || sct_nuls="?"
  sct_nuls="${sct_nuls//[[:space:]]/}"
fi
if [ ! -f "$sct_doc" ] || [ ! -f "$sct_manifest" ] || [ ! -f "$sct_gfm" ]; then
  echo "FAIL: $sct_doc, $sct_manifest and $sct_gfm must all exist for the claim trace"
  sct_fail=1
elif [ "$sct_nuls" != 0 ]; then
  case "$sct_nuls" in
    ''|*[!0-9]*) echo "FAIL: could not count NUL bytes in $sct_doc (tr or wc failed) — the claim trace cannot run" ;;
    *) echo "FAIL: $sct_doc: NUL byte ($sct_nuls in the document) — outside the traced subset: awk would cut the line at it and never judge what follows; remove it" ;;
  esac
  sct_fail=1
else
  # One awk pass over the manifest, then two over the document (bytes first,
  # so a document outside the subset is reported once, not as a cascade). It
  # prints
  #   F<TAB>message                              a failure, already worded
  #   E<TAB>row<TAB>id<TAB>kind(P|S)<TAB>item    an evidence item for the
  #                                              filesystem checks below
  #   O<TAB>headings<TAB>exempt<TAB>counts       once, at the end
  # and nothing it printed is trusted unless it exits 0 AND printed O.
  # LC_ALL=C: every awk (BWK on macOS, mawk on ubuntu, gawk) then reads bytes.
  # DEFERRED: AB#858 (R21)
  sct_out="$(SCT_MAN="$sct_manifest" SCT_DOC="$sct_doc" LC_ALL=C awk '
    function fail(m) { print "F\t" m }
    function kebab(s) { return s ~ /^[a-z0-9]+(-[a-z0-9]+)*$/ }
    function lead(s,   i) { i = 0; while (substr(s, i + 1, 1) == " ") i++; return i }
    # The one container-stripping loop: leading spaces, `>`, a list marker
    # (-, *, +, N. or N), then a space or the end of the line) or a footnote
    # prefix [^x]:, in any mix and order, until nothing more strips. NC is
    # non-zero when it removed a marker, not only spaces.
    # DEFERRED: AB#858 (SR-19)
    function strip(s,   p) {
      NC = 0
      while (1) {
        # Spaces, `>` and space-followed list markers in one match: one copy
        # however long the run (no quadratic re-copying per marker).
        if (match(s, /^([ >]|[-*+] |[0-9]+[.)] )+/)) { if (substr(s, 1, RLENGTH) ~ /[^ ]/) NC++; s = substr(s, RLENGTH + 1) }
        if (s ~ /^([-*+]|[0-9]+[.)])$/) { NC++; return "" }
        if (substr(s, 1, 2) == "[^" && (p = index(s, "]")) > 3 && substr(s, p + 1, 1) == ":") { s = substr(s, p + 2); NC++; continue }
        return s
      }
    }
    # Leading spaces and `>` only (for the dash-underline test).
    function strip_bq(s) { return match(s, /^[ >]+/) ? substr(s, RLENGTH + 1) : s }
    # Does T (de-indented) close the open fence? Same character, at least as
    # long, nothing after it but spaces.
    function closes(t,   r) {
      if (substr(t, 1, flen) != fstr) return 0
      r = substr(t, flen + 1)
      while (substr(r, 1, 1) == fch) r = substr(r, 2)
      return r ~ /^ *$/
    }
    # Status words of a heading. Returns "", one of the four statuses, or
    # "!two <a> <b>", "!neg <words>", "!char <what>", "!mark <character>".
    function label_class(txt,   s, p, q, i, n, w, k, c, cls, neg, seen) {
      s = txt
      # No inline markup at all (MARK): then nothing needs decoding or
      # stripping before the words are read. Reports the leftmost one.
      # DEFERRED: AB#858 (CR28)
      p = 0
      for (i = 1; i <= length(MARK); i++) if ((q = index(s, substr(MARK, i, 1))) && (!p || q < p)) p = q
      if (p) return "!mark " substr(s, p, 1)
      gsub(/\342\200\223|\342\200\224|\342\200\246|\342\206\222|\342\206\220|\302\267|\302\240/, " ", s)
      gsub(/\342\200\230|\342\200\231/, "\047", s)
      gsub(/\342\200\234|\342\200\235/, "\"", s)
      if (s ~ /[\200-\377]/) return "!char a non-ASCII character"
      s = tolower(s)
      gsub(/n\047t/, " not", s)
      gsub(/[^a-z]+/, " ", s)
      n = split(s, w, " "); cls = ""; neg = ""; split("", seen)
      for (i = 1; i <= n; i++) {
        k = w[i]; c = ""
        # DEFERRED: AB#858 (CR24)
        if (k in NEG) { if (neg == "") neg = k; continue }
        if (k == "partial" || k == "partially" || k == "partly") { c = "partial"; if (i < n && (w[i + 1] in ENF)) i++ }
        else if (k == "in" && i < n && (w[i + 1] == "place" || w[i + 1] == "force" || w[i + 1] == "effect")) { c = "enforced"; k = k " " w[i + 1]; i++ }
        else if (k in ENF) c = "enforced"
        else if (k == "aspirational" || k == "deferred") c = k
        else if ((substr(k, 1, 2) == "un" && (substr(k, 3) in ENF)) || (substr(k, 1, 3) == "non" && (substr(k, 4) in ENF)) || k == "inactive" || k == "incomplete" || k == "disabled") return "!neg " k
        if (c == "") continue
        if (neg != "") return "!neg " neg " … " k
        if (!(c in seen)) { seen[c] = 1; cls = (cls == "" ? c : cls " " c) }
      }
      return (cls ~ / /) ? "!two " cls : cls
    }
    # The tail of the FAIL for a heading that holds markup character C.
    function markmsg(c) {
      return " contains the inline-markup character \047" c "\047 — a heading may use none of " MARKS " (tags, comments, links, images, entities, escapes, emphasis and code spans can hide a status word or show one the text does not hold); reword it in plain text"
    }
    # A heading was recognised at line L: classify it (title, exempt, in
    # scope) and hold it until the next line says whether it is anchored.
    function heading(l, lvl, txt,   k) {
      nh++
      if (nh == 1 && lvl == 1) k = "T"
      else {
        if (inir && lvl <= 2) inir = 0
        if (lvl == 2 && !irseen && index(txt, "Incident response") == 1) { irseen = 1; inir = 1; k = "X" }
        else if (inir) k = "X"
        else if (lvl == 2 && !relseen && txt == "Related") { relseen = 1; k = "X" }
        else k = "H"
      }
      pend = 1; ph_l = l; ph_k = k; ph_t = txt
    }
    function settle(id,   cls, where) {
      pend = 0
      cls = label_class(ph_t); where = doc ":" ph_l ": "
      if (ph_k != "H") {
        if (cls ~ /^!mark/) fail(where (ph_k == "T" ? "the title" : "exempt heading") " \"" ph_t "\"" markmsg(substr(cls, 7)))
        else if (cls ~ /^!char/) fail(where (ph_k == "T" ? "the title" : "exempt heading") " \"" ph_t "\" contains " substr(cls, 7) " — headings are matched in plain ASCII (dashes, curly quotes, ellipsis, arrows aside); spell it in ASCII")
        else if (cls != "") fail(where (ph_k == "T" ? "the title" : "exempt heading") " \"" ph_t "\" carries a status word — an exempt heading makes no claim")
        if (id != "-") fail(where "claim anchor under " (ph_k == "T" ? "the title" : "an exempt heading") " (\"" ph_t "\") — exempt headings are not traced")
        if (ph_k == "X") nx++
        return
      }
      nin++
      if (id == "-") { fail(where "heading \"" ph_t "\" has no claim anchor (<!-- claim: <id> --> on the next line)"); return }
      if (!kebab(id)) { fail(where "heading \"" ph_t "\" has claim id \047" id "\047, which is not lower-kebab"); return }
      if (id in anch) { fail(where "duplicate claim id \047" id "\047 (heading \"" ph_t "\")"); return }
      anch[id] = ph_l
      if (!(id in st)) { fail(where "claim anchor \047" id "\047 has no row in " man); return }
      if (cls ~ /^!mark/) fail(where "heading \"" ph_t "\"" markmsg(substr(cls, 7)))
      else if (cls ~ /^!char/) fail(where "heading \"" ph_t "\" contains " substr(cls, 7) " — status words are matched in plain ASCII, and a homoglyph or invisible character could hide one; spell it in ASCII")
      else if (cls ~ /^!neg/) fail(where "heading \"" ph_t "\" negates a status word (" substr(cls, 6) ") — ambiguous; name the status positively (aspirational, deferred, partial)")
      else if (cls ~ /^!two/) fail(where "heading \"" ph_t "\" names two statuses (" substr(cls, 6) ") — ambiguous")
      else if (cls != "" && cls != st[id]) fail(where "heading \"" ph_t "\" is labelled " cls " but its row \047" id "\047 is " st[id])
    }
    BEGIN {
      man = ENVIRON["SCT_MAN"]; doc = ENVIRON["SCT_DOC"]
      split("enforced enforces enforcing implemented shipped ships active live complete completed enabled deployed operational", t, " ")
      for (i in t) ENF[t[i]] = 1
      split("not never no non nor none neither", t, " ")
      for (i in t) NEG[t[i]] = 1
      split("enforced partial aspirational deferred", STS, " ")
      MARK = "<>[]&\\`*_~!$"; MARKS = ""
      for (i = 1; i <= length(MARK); i++) MARKS = MARKS (i > 1 ? " " : "") substr(MARK, i, 1)
      prevblank = 1
    }

    # ---- the manifest ------------------------------------------------------
    FILENAME == man {
      row = $0
      if (row ~ /^#/ || row ~ /^[ \t]*$/) next
      if (row ~ /^@baseline/) {
        if (row !~ /^@baseline (enforced|partial|aspirational|deferred)=[a-z0-9,-]* *$/) {
          fail(man ":" FNR ": malformed @baseline (want @baseline <enforced|partial|aspirational|deferred>=<id>,<id>…): " row); next
        }
        nbl++
        b = row; sub(/^@baseline /, "", b); sub(/ +$/, "", b)
        bs = substr(b, 1, index(b, "=") - 1); bv = substr(b, index(b, "=") + 1)
        blseen[bs] = 1
        k = (bv == "") ? 0 : split(bv, bw, ",")
        for (i = 1; i <= k; i++) {
          if (!kebab(bw[i])) fail(man ":" FNR ": @baseline entry \047" bw[i] "\047 is not a lower-kebab claim id")
          else if (bw[i] in bst) fail(man ":" FNR ": claim id \047" bw[i] "\047 is listed twice in the @baseline lines")
          else bst[bw[i]] = bs
        }
        next
      }
      if (gsub(/\|/, "|", row) != 2) { fail(man ":" FNR ": malformed row (want claim-id|status|evidence): " row); next }
      split(row, f, "|"); id = f[1]; s = f[2]; ev = f[3]
      if (!kebab(id)) { fail(man ":" FNR ": claim id \047" id "\047 is not lower-kebab"); next }
      if (id in st) { fail(man ":" FNR ": duplicate claim id \047" id "\047"); next }
      if (s != "enforced" && s != "partial" && s != "aspirational" && s != "deferred") {
        fail(man ":" FNR ": row \047" id "\047 has unknown status \047" s "\047 (enforced|partial|aspirational|deferred)"); next
      }
      st[id] = s; rows[++nr] = id; cnt[s]++
      # Evidence: space-separated repo paths, then zero or more section:<name>
      # items, each running to the next `section:` word or the end of the field.
      n = split(ev, w, " "); cur = ""; insec = 0; items = 0; tested = 0
      for (i = 1; i <= n; i++) {
        if (w[i] ~ /^section:/) {
          if (insec) { print "E\t" FNR "\t" id "\tS\t" cur; items++ }
          cur = substr(w[i], 9); insec = 1; tested = 1
        } else if (insec) cur = cur " " w[i]
        else {
          print "E\t" FNR "\t" id "\tP\t" w[i]; items++
          if (w[i] ~ /\.bats$/) tested = 1
        }
      }
      if (insec) { print "E\t" FNR "\t" id "\tS\t" cur; items++ }
      if (!items && (s == "enforced" || s == "partial")) fail(man ":" FNR ": row \047" id "\047 is " s " but names no evidence")
      else if (s == "enforced" && !tested) fail(man ":" FNR ": row \047" id "\047 is enforced but cites no .bats test and no section: — enforced needs an executed check")
      next
    }

    # ---- the document, pass 1: bytes ---------------------------------------
    FILENAME == doc && FNR == 1 { dp++ }
    FILENAME == doc && dp == 1 {
      if (FNR == 1 && substr($0, 1, 3) == "\357\273\277") bom = 1
      if (index($0, "\t")) { if (!ntab++) ftab = FNR }
      if (index($0, "\r")) { if (!ncr++) fcr = FNR }
      if ($0 ~ /[\001-\010\013\014\016-\037\177]/) { if (!nctl++) fctl = FNR }
      next
    }

    # ---- the document, pass 2: the subset ----------------------------------
    FILENAME == doc && FNR == 1 {
      if (ntab) fail(doc ":" ftab ": TAB character (on " ntab " line(s), the first here) — outside the traced subset: a tab\047s width decides what renders as a heading; use spaces")
      if (ncr) fail(doc ":" fcr ": carriage return (on " ncr " line(s), the first here) — CR or CRLF line endings are outside the traced subset; save the file with LF line endings")
      if (nctl) fail(doc ":" fctl ": ASCII control character (on " nctl " line(s), the first here) — outside the traced subset; remove it")
      if (bom) fail(doc ":1: UTF-8 byte-order mark at the start of the file — outside the traced subset: a renderer that skips it reads line 1 as a heading the gate would not; save the file without a BOM")
      bad = (ntab || ncr || nctl || bom)
      if (bad) fail(doc ": not traced further until it is inside the subset")
    }
    FILENAME == doc {
      if (bad) next
      line = $0
      if (pend) {
        if (line ~ /^<!-- claim: [^ ]+ --> *$/) {
          a = line; sub(/^<!-- claim: /, "", a); sub(/ --> *$/, "", a)
          settle(a); prevblank = 0; next
        }
        settle("-")
      }

      # Inside a fenced code block.
      if (fence) {
        if (line ~ /^ *$/) next
        n = lead(line)
        # DEFERRED: AB#858 (CR16)
        if (n < fk) {
          fail(doc ":" FNR ": line is indented less than the fence opened at line " fl " — ambiguous (does a list item end here?); indent it to the fence or close the fence first")
          fence = 0
        } else {
          if (closes(substr(line, n + 1))) {
            if (n <= 3) { fence = 0; prevblank = 0; next }
            fail(doc ":" FNR ": the closer for the fence opened at line " fl " is indented 4+ spaces — ambiguous (a closer inside a list item, code at the top level); dedent it")
          }
          next
        }
      }

      r = strip(line); nc = NC; n0 = lead(line)
      if (tolower(line) ~ /<h[1-6]([^a-z0-9]|$)/)
        fail(doc ":" FNR ": raw HTML heading tag (<h1>..<h6>) — outside the traced subset; use a column-0 # heading")

      # Setext underlines.
      # DEFERRED: AB#858 (R19)
      d = strip_bq(line); gsub(/ /, "", d)
      if (d ~ /^-+$/) {
        if (!prevblank) fail(doc ":" FNR ": a line of dashes directly under text is a setext heading underline — outside the traced subset; put a blank line above a thematic break, or use a column-0 # heading")
        prevblank = 0; next
      }
      if (r ~ /^=+ *$/) {
        fail(doc ":" FNR ": a line of = signs is a setext heading underline — outside the traced subset; use a column-0 # heading")
        prevblank = 0; next
      }
      # Blank means spaces only. A line of nothing but spaces and `>` is not
      # blank: an indented `>` can be paragraph continuation text, so it
      # clears prevblank (and does not fail by itself). A line of nothing but
      # container markers is paragraph text to CommonMark (an empty list item
      # cannot interrupt a paragraph), so a dash line under it would be an
      # underline.
      if (r == "") {
        if (line ~ /^ *$/) { prevblank = 1; next }
        if (strip_bq(line) == "") { prevblank = 0; next }
        fail(doc ":" FNR ": a line holding only an empty list item or a bare footnote prefix (*, +, -, N., N) or [^x]:) — outside the traced subset: it is not a blank line, and a line of dashes under it would be a heading underline; give the item text, or remove it")
        prevblank = 0; next
      }
      prevblank = 0

      # ATX headings: only at column 0.
      hl = 0; if (match(r, /^#+/)) hl = RLENGTH
      if (hl >= 1 && hl <= 6 && (length(r) == hl || substr(r, hl + 1, 1) == " ")) {
        if (nc || n0) {
          fail(doc ":" FNR ": heading-like line that is not a column-0 # heading (indented, or inside a blockquote, list item or footnote) — outside the traced subset; move it to column 0, or escape the # as \\#")
          next
        }
        txt = substr(line, hl + 1)
        sub(/^ +/, "", txt); sub(/ +$/, "", txt)
        if (txt ~ /^#+$/) txt = ""
        sub(/ +#+$/, "", txt)
        heading(FNR, hl, txt); next
      }

      # Fence opener.
      if (substr(r, 1, 3) == "```" || substr(r, 1, 3) == "~~~") {
        c = substr(r, 1, 1); k = 0
        while (substr(r, k + 1, 1) == c) k++
        if (!(c == "`" && index(substr(r, k + 1), "`"))) {
          if (nc) { fail(doc ":" FNR ": fence marker after a blockquote, list or footnote marker — outside the traced subset; open the fence on a line of its own"); next }
          if (n0 <= 3) { fence = 1; fch = c; flen = k; fstr = substr(r, 1, k); fk = n0; fl = FNR; next }
          # 4+ spaces: inside a list item this can open a real fence, which
          # the gate would not track (its content could then open a phantom
          # fence here that hides a real heading). A fence nested in a list
          # item therefore fails at its opener; tracking list-item offsets to
          # accept it is the deferred part.
          # DEFERRED: AB#858 (R16)
          fail(doc ":" FNR ": fence marker indented 4+ spaces — ambiguous (a fence inside a list item, or a line of indented code); outside the traced subset: open fences at 0-3 spaces outside any list item")
          next
        }
      }

      # Raw HTML: only a one-line comment may start a line.
      if (substr(r, 1, 1) == "<") {
        if (r ~ /^<!--/ && r ~ /--> *$/ && index(substr(r, 5), "-->")) {
          if (r ~ /^<!-- *claim:/) fail(doc ":" FNR ": claim anchor is not on the line directly after an in-scope heading")
        } else fail(doc ":" FNR ": line starts with raw HTML — outside the traced subset (only a one-line <!-- … --> comment may start a line); reword it, or put the tag in backticks")
      }
    }

    END {
      if (pend) settle("-")
      if (fence) fail(doc ":" fl ": fence opened here is never closed — every heading after it would be invisible")
      if (!bad) {
        for (i = 1; i <= nr; i++) if (!(rows[i] in anch)) fail(man ": row \047" rows[i] "\047 has no claim anchor in " doc)
        if (nin == 0) fail(doc ": no in-scope heading found — the trace would pass vacuously")
      }
      if (!nbl) fail(man ": no @baseline lines — the reviewed per-id statuses are missing (want @baseline <status>=<id>,<id>… for each status)")
      else {
        for (i = 1; i <= 4; i++) if (!(STS[i] in blseen)) fail(man ": no @baseline " STS[i] "= line — every status needs one, even when it lists no id")
        for (i = 1; i <= nr; i++) {
          id = rows[i]
          if (!(id in bst)) fail(man ": row \047" id "\047 (" st[id] ") is not in the reviewed @baseline — add it to the @baseline " st[id] "= line in the same change")
          else if (bst[id] != st[id]) fail(man ": row \047" id "\047 is " st[id] " but the reviewed @baseline has it " bst[id] " — a status moved; move the id to the @baseline " st[id] "= line in the same change so the move is a reviewed diff")
        }
        for (b in bst) if (!(b in st)) fail(man ": @baseline lists \047" b "\047, which has no manifest row — remove it")
      }
      print "O\t" nin "\t" (nx + 0) "\t" (cnt["enforced"] + 0) " enforced, " (cnt["partial"] + 0) " partial, " (cnt["aspirational"] + 0) " aspirational, " (cnt["deferred"] + 0) " deferred"
    }
  ' "$sct_manifest" "$sct_doc" "$sct_doc")"
  sct_rc=$?
  if [ "$sct_rc" -ne 0 ] || ! grep -q '^O	' <<<"$sct_out"; then
    echo "FAIL: the claim-trace parser exited $sct_rc or printed no summary — nothing it printed is trusted"
    sct_fail=1
  fi

  # Tracked files, read once; the tree must BE a git work tree's top, or a
  # parent repository's index would answer for it.
  sct_tracked=""
  if [ "$(git rev-parse --show-toplevel 2>/dev/null)" != "$(pwd -P)" ]; then
    echo "FAIL: $ROOT is not the top of a git work tree — evidence cannot be checked as tracked"
    sct_fail=1
  elif ! sct_tracked="$(git -c core.quotepath=off ls-files 2>/dev/null)"; then
    echo "FAIL: git ls-files failed — evidence cannot be checked as tracked"
    sct_fail=1
  fi

  sct_bats=()
  sct_bats_rows=()
  sct_secs=()
  sct_cited=""
  sct_summary=""
  while IFS= read -r sct_line; do
    sct_kind="${sct_line%%	*}"
    case "$sct_kind" in
      F) echo "FAIL: ${sct_line#F	}"; sct_fail=1 ;;
      O) IFS='	' read -r sct_kind sct_a sct_b sct_c <<<"$sct_line"
         sct_summary="$sct_a in-scope security.md headings each trace to a manifest row with resolving evidence ($sct_c; $sct_b exempt headings besides the title; every status matches the reviewed @baseline)" ;;
      E)
        IFS='	' read -r sct_kind sct_a sct_b sct_c sct_d <<<"$sct_line"
        sct_where="$sct_manifest:$sct_a: row '$sct_b' evidence"
        if [ "$sct_c" = "S" ]; then
          sct_secs+=("$sct_a	$sct_b	$sct_d")
          sct_cited="$sct_cited$sct_d$sct_nl"
          continue
        fi
        case "$sct_d" in
          /*|.|..|./*|../*|*/.|*/..|*/./*|*/../*|*//*|*/)
            echo "FAIL: $sct_where '$sct_d' is not a repo-relative path"; sct_fail=1; continue ;;
          # DEFERRED: AB#858 (CR17)
          "$sct_doc"|"$sct_manifest"|*.[mM][dD]|*.[mM][aA][rR][kK][dD][oO][wW][nN])
            echo "FAIL: $sct_where '$sct_d' is the traced document, the manifest or Markdown — prose is not evidence"; sct_fail=1; continue ;;
        esac
        # No symlink at any segment: with no `.`/`..` segment either, the path
        # then resolves under the repo root.
        sct_pre=""; sct_rest="$sct_d"; sct_link=0
        while [ -n "$sct_rest" ]; do
          case "$sct_rest" in
            */*) sct_pre="${sct_pre:+$sct_pre/}${sct_rest%%/*}"; sct_rest="${sct_rest#*/}" ;;
            *)   sct_pre="${sct_pre:+$sct_pre/}$sct_rest"; sct_rest="" ;;
          esac
          if [ -L "$sct_pre" ]; then sct_link=1; break; fi
        done
        if [ "$sct_link" -eq 1 ]; then
          echo "FAIL: $sct_where '$sct_d' is or passes through a symlink ('$sct_pre')"; sct_fail=1
        elif [ ! -f "$sct_d" ]; then
          echo "FAIL: $sct_where '$sct_d' does not exist"; sct_fail=1
        elif ! sct_in "$sct_d" "$sct_tracked"; then
          echo "FAIL: $sct_where '$sct_d' is not tracked by git"; sct_fail=1
        else
          case "$sct_d" in
            *.bats) sct_bats+=("$sct_d"); sct_bats_rows+=("$sct_a	$sct_b	$sct_d") ;;
          esac
        fi
        ;;
    esac
  done <<<"$sct_out"

  # section: items. A section counts only if it is real, its code does not
  # read the traced document or the manifest (this trace does, so it can
  # never evidence itself), and the REQ-543 reader accepts a covered row for
  # it.
  if [ "${#sct_secs[@]}" -gt 0 ]; then
    # Section bodies run from one `echo "== … =="` header to the next; only
    # code lines count (a comment above the next header is not its code).
    # DEFERRED: AB#858 (CR25, CR27)
    sct_docsec="$(SCT_SCAN=1 LC_ALL=C awk '
      /^[ \t]*#/ { next }
      /^[ \t]*echo "== .* =="$/ { cur = $0; sub(/^[ \t]*echo "== /, "", cur); sub(/ =="$/, "", cur); next }
      cur != "" && !(cur in seen) && (index($0, "security.md") || index($0, "security-claims.manifest")) { seen[cur] = 1; print cur }
    ' "$sct_self")"
    sct_src=$?
    sct_covered="$(gfc_rows "$sct_gfm" sct_cov_row)"
    sct_crc=$?
    if [ "$sct_src" -ne 0 ]; then
      echo "FAIL: could not scan $sct_self for sections that read the document (awk exit $sct_src)"; sct_fail=1
    elif [ "$sct_crc" -ne 0 ]; then
      echo "FAIL: could not read $sct_gfm for covered falsification rows"; sct_fail=1
    else
      for sct_r in "${sct_secs[@]}"; do
        IFS='	' read -r sct_a sct_b sct_d <<<"$sct_r"
        sct_where="$sct_manifest:$sct_a: row '$sct_b' evidence 'section:$sct_d'"
        if [ -z "$sct_d" ] || ! sct_in "$sct_d" "$VC_SECTIONS"; then
          echo "FAIL: $sct_where is not a validate-config.sh section"; sct_fail=1
        elif sct_in "$sct_d" "$sct_docsec"; then
          echo "FAIL: $sct_where reads docs/security.md or the claims manifest (this trace is one such section) — a doc-reading check is not evidence"; sct_fail=1
        elif ! sct_in "$sct_d" "$sct_covered"; then
          echo "FAIL: $sct_where has no covered falsification row in $sct_gfm that the REQ-543 check accepts"; sct_fail=1
        fi
      done
    fi
  fi

  # A cited test file that reads the traced document (or the manifest) is a
  # doc grep, not evidence: one grep over every cited .bats file.
  if [ "${#sct_bats[@]}" -gt 0 ]; then
    sct_docgrep="$(grep -lF -e 'security.md' -e 'security-claims.manifest' -- "${sct_bats[@]}")"
    sct_grc=$?
    if [ "$sct_grc" -gt 1 ]; then
      echo "FAIL: could not read the cited .bats evidence (grep exit $sct_grc)"; sct_fail=1
    else
      for sct_r in "${sct_bats_rows[@]}"; do
        IFS='	' read -r sct_a sct_b sct_d <<<"$sct_r"
        if sct_in "$sct_d" "$sct_docgrep"; then
          echo "FAIL: $sct_manifest:$sct_a: row '$sct_b' evidence '$sct_d' reads docs/security.md or the claims manifest — a doc-grep test is not evidence"
          sct_fail=1
        fi
      done
    fi
  fi

  if [ "$sct_fail" -eq 0 ]; then
    echo "ok:   $sct_summary"
  fi
fi
[ "$sct_fail" -eq 0 ] || fail=1

exit "$fail"
