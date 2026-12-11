#!/usr/bin/env bash
#
# verify-requirement-adoption.sh — REQ-636. Does this repository actually
# practise requirement-mapped verification, or does it merely say it does?
#
# THE PROBLEM. Every governance mechanism in this harness assumes a repo where
# a requirement can be traced to the test that proves it: the drain's
# verification bar, `record-verification.sh`'s release write-back, the
# falsification manifest, the whole Requirements-to-Release model. That
# assumption was never checked. A repo with no requirements manifest at all, or
# with a suite whose tests name no requirement, drained exactly like one that
# had both — the harness just quietly produced evidence nothing could be mapped
# back to. "Adopt the model" was prose in an onboarding doc, and prose is not a
# control: an agent that skips it is indistinguishable from one that followed
# it. This script is the mechanical form of that instruction.
#
# ENFORCEMENT SURFACE, stated honestly: this is a SCRIPT the drain is
# INSTRUCTED to run (`home/skills/drain/SKILL.md` § 0 step 4), not yet a hook
# that fires whether or not anybody remembers. An agent that skips the step is
# still indistinguishable from one that ran it — the same residual gap every
# other § 0 preflight check has. Hook-level enforcement is tracked as AB#684;
# do not read this header as claiming it.
#
# WHAT ADOPTION MEANS HERE. Two artifacts, both required, each catching the
# other's decay:
#
#   1. A REQUIREMENTS MANIFEST — `.claude/requirements.json` — declaring the
#      requirement ids this component commits to verify. It lives beside
#      `.claude/gate.json` because that is the one directory a harness-onboarded
#      repo is guaranteed to have; `tests/`, `docs/` and `spec/` are all
#      project-shaped, `.claude/` is not.
#   2. TESTS THAT NAME THE REQUIREMENT THEY VERIFY, in one of the forms
#      `_ADOPT_ANNOTATION` below spells out — and ONLY inside files whose names
#      match the test-file contract in `_ADOPT_TEST_FILE_PRED`.
#
# The check is the SET COMPARISON between them, in BOTH directions, because
# each direction alone is gameable:
#
#   * `unmapped_requirements` — declared in the manifest, proven by no test.
#     This is the honest onboarding gap: a repo that has written down what it
#     must verify and has not yet verified it.
#   * `undeclared_requirements` — named by a test, absent from the manifest.
#     This is the anti-drift direction, and it is why the manifest cannot be
#     satisfied by declaring nothing: a manifest that stops describing the suite
#     is as broken as one that was never written.
#
# A manifest that declares zero requirements, or a suite with zero annotations,
# is adoption-INCOMPLETE — not "nothing to check, proceed". Emptiness is the
# state this whole check exists to catch, so it can never be the state that
# passes it.
#
# WHY THE EVIDENCE IS SCOPED TO TEST FILES (AB#640 security round, HIGH-4).
# The first cut harvested the annotation out of ANY file under a declared root,
# with no name constraint and no exclusion of the manifest's own directory. A
# repo containing EXACTLY ONE file — the attacker's manifest, whose entries
# carried `"note": "@verifies REQ-636"`, with `test_roots: ["."]` — therefore
# reported `adopted: true`. Both set directions were satisfied by the same
# attacker-authored file, so the two-direction check could not help: the
# manifest was its own evidence. These constraints NARROW that, and the
# distinction matters — see the honest statement of scope below:
#   * only files matching the test-file name contract are scanned, and never a
#     data/doc extension (`_ADOPT_EXCLUDED_EXTS`: .json .yaml .yml .md .txt
#     .csv, case-insensitive) — enforced in `_adopt_scan`'s find;
#   * the comment form must sit behind a COMMENT LEADER at the start of its
#     line (`_ADOPT_ANNOTATION`, form 1), so a string that merely contains the
#     token is not an annotation;
#   * `.git/`, `.claude/` and the manifest file itself are never scanned — and
#     "itself" is checked by INODE as well as by path, so a hard link to the
#     manifest under a test-file name is refused by name;
#   * a manifest that is a SYMLINK is refused outright (only its directory is
#     resolved, so its target could otherwise sit in a test root unseen);
#   * a declared root that CONTAINS the manifest is refused by name (which is
#     what refuses `"."` whenever the manifest sits at the default location).
#
# WHAT THIS HARVEST IS AND IS NOT — the claim here was WRONG, not merely
# incomplete, and the correction is the point. An earlier version of this
# comment said those constraints "close" the bypass. They do not. They close the
# SELF-REFERENTIAL loop: the manifest can no longer be read as proof of itself.
# They do NOT establish that the evidence is authentic. Worse, the extension
# exclusion and the leader anchor were DESCRIBED here before they were
# IMPLEMENTED, and an independent review measured all of these passing with
# `adopted: true` under R3 `regulated`, adoption=enforce:
#   * `tests/fixtures.test.json` holding `{"note": "@verifies REQ-7"}`;
#   * `tests/test_data.yaml` holding `it("REQ-7: fabricated", x)` as a scalar;
#   * `tests/NotesSpec.md` holding the prose "This repo @verifies REQ-7 by
#     inspection.";
#   * `.claude/requirements.json` as a symlink to a real
#     `tests/manifest.test.js` whose manifest text carried `it('REQ-7: self')`.
# Each now has a test that fails without its control. What is STILL accepted
# — stated exactly, because the previous wording ("a code file that really is
# named like a test") was narrower than the code: ANY file whose name fits the
# test-file contract and whose final extension is not one of the six excluded
# ones is scanned, and in it any line that fits the grammar counts. That
# includes a forged annotation in a real test file, and a leader-prefixed line
# in a doc-like file the blocklist does not name — `# @verifies REQ-7` as a
# heading in `NotesSpec.rst` or `NotesSpec.markdown`, or in `x.test.json.`
# and `test_data.yaml.bak`. See `_ADOPT_EXCLUDED_EXTS`. So:
#
#   THE HARVEST IS A FLOOR, NOT AN AUTHENTICITY PROOF. It answers "does this
#   repo's suite claim to cover these requirements", not "do these tests pass"
#   and not "is this claim honest". A SKIPPED test mints evidence here —
#   `@test "REQ-1: x" { skip "later"; }` counts — because nothing in this script
#   runs the suite. `record-verification.sh` is what scores actual results, and
#   it refuses to count a TAP SKIP/TODO as a Pass (AB#538).
#
# `annotated_files` is in the report for exactly this reason: a reviewer can see
# at a glance when a repo's entire "evidence" is one data file.
#
# WHY BOTH GRAMMARS (AB#640 functional review, MAJOR-1). The release write-back
# scores a requirement off the TAP RESULT NAME — `^(ok|not ok) N REQ-NNN:`,
# i.e. a test DECLARED as `@test "REQ-NNN: ..."` — and treats the
# `# @verifies REQ-NNN` comment only as a secondary fallback. A gate that
# recognized only the comment therefore refused requirements this repo's suite
# really does name: `forge-conformance.bats` names REQ-553 in three test
# declarations and carries no comment. Both forms are recognized here, in ONE
# place.
#
# THE SCOPES DIFFER, and this gate is the WIDER one. release.yml passes no
# `--test-results`, so record-verification.sh runs `bats tests/requirements/`
# only and its fallback harvest is anchored to `^# @verifies` under
# `tests/requirements/`. `forge-conformance.bats` lives in `tests/harness/` and
# is never scored at release. "adopted" here can therefore include requirements
# the release write-back never posts a result for — adoption is a claim about
# the suite, not a promise of a release Pass.
#
# SEVERITY IS NOT A FLAG. It is read from the repo's resolved governance
# posture — `scripts/governance-profile.sh`'s `dials.adoption` — so the same
# input cannot produce a refusal or a shrug depending on how the caller was
# invoked:
#
#   adoption=enforce  ->  incomplete adoption EXITS 3 (the drain stops)
#   adoption=warn     ->  incomplete adoption is announced, EXIT 0
#
# An UNDECLARED posture resolves to the most-governed profile, so "forgot to
# declare" gets `enforce` — the secure default is the resolver's guarantee, not
# a default repeated here. And `warn` is reported DIFFERENTLY depending on where
# it came from: a profile that prescribes it (R1 `adopting`) is the declared
# adoption phase, whereas an override BELOW the profile's prescribed `enforce`
# is a single-dial DOWNGRADE of a stricter repo. Calling the second one "the
# declared adoption phase" was false on both halves (AB#640 security round,
# MEDIUM-2), so the deviation is read out of the resolver and said out loud.
#
# NEVER FAIL OPEN. Every way this check can fail to reach an answer — the wrong
# shell, jq missing, the repo unreadable, the posture unresolvable, an internal
# step that could not complete, the manifest absent, a directory, unreadable,
# unparseable, ambiguous, or the wrong shape — ends in a refusal (exit 3) or a
# stop (exit 65), with a named message. There is no path on which "I could not
# tell" means "proceed". Two concrete holes this had and no longer has:
#   * Invoked as `sh verify-requirement-adoption.sh`, bash runs in POSIX mode,
#     the process substitutions below are a syntax error, and bash 3.2 reports
#     it and EXITS 0 — the one status the drain reads as "adopted, proceed".
#     Verified for clean, unadopted and duplicate-key repos alike. The POSIX
#     refusal is therefore the FIRST thing in the file, ahead of any construct
#     that could fail to parse (AB#640 security round, HIGH-1).
#   * An oversized manifest overflowed `jq --argjson` on the report builder's
#     ARGV ("Argument list too long"), producing exit 126/1, empty stdout and
#     not one `drain[adoption]:` line. Ids are length-bounded, the report is
#     built from FILES rather than argv, and every top-level substitution is
#     routed through `_adopt_stop` (AB#640 security round, HIGH-3).
#
# THE TARGET REPO IS UNTRUSTED. It is the whole point of the check that this
# may be pointed at a repository nobody has reviewed. Consequently:
#   * The RESOLVER this runs is the harness's own copy, addressed from this
#     script's REAL location — `BASH_SOURCE[0]` is resolved through symlinks
#     first. Without that, a symlink planted at
#     `<target>/scripts/verify-requirement-adoption.sh` made the harness root
#     resolve to the TARGET, so the target's own
#     `scripts/governance-profile.sh` was EXECUTED and chose its own severity
#     (AB#640 security round, HIGH-2). The resolved harness root is reported, so
#     a caller can see which tree answered.
#   * Nothing read out of the manifest is interpolated into a shell command.
#     Declared test roots reach `find` as argv elements, never as text.
#   * Values echoed into a diagnostic are sanitized: every control character
#     removed and the length bounded, so a crafted requirement id cannot forge
#     a second `drain[adoption]:` line, repaint a terminal, or bury the rest of
#     the message (the same guarantee `scripts/governance-profile.sh` makes,
#     implemented the same way — see san()/san_path() below).
#   * The manifest must READ THE WAY IT RESOLVES: duplicate keys, several
#     concatenated top-level values, an empty file and a non-object root are
#     refused rather than interpreted, because a parser keeping the last
#     occurrence while a reviewer reads the first is a silent-downgrade
#     primitive. The same discipline is applied to `test_roots`, where a value
#     carrying a newline used to read as TWO roots (and so pulled `.claude`
#     into the scan) while a reviewer saw one.
#
# Usage:
#   verify-requirement-adoption.sh [--repo DIR] [--manifest PATH] [--quiet]
#       Check adoption and print the report as JSON on stdout.
#   verify-requirement-adoption.sh --repo DIR --print-manifest
#       Render a manifest derived from the repo's CURRENT annotations, for an
#       operator to review and commit. Regeneration aid only: it resolves no
#       posture and enforces nothing.
#   --quiet suppresses only the SUCCESS line. A warning, a refusal and a stop
#       are never silenceable — a flag that could delete them would delete the
#       whole point of `adoption=warn` (AB#640 security round, MEDIUM-1).
#
# Exit:
#   0   adoption complete — or incomplete under `adoption=warn`, announced
#   3   adoption incomplete under `adoption=enforce` — REFUSED
#   64  usage error, or the wrong shell (POSIX mode / not bash)
#   65  cannot determine (fail closed): jq missing, repo unreadable, the
#       governance posture unresolvable, or an internal step that failed
#   Any other status is NOT a pass. Callers must treat anything outside
#   {0,3,64,65} as a STOP: 127 means the script is absent, and a crash is not
#   an opinion about adoption.

# -----------------------------------------------------------------------------
# SHELL GUARDS — first, and before any construct that a non-bash or POSIX-mode
# shell could fail to PARSE. Order is load-bearing: bash reads a script
# incrementally, so an early exit runs before a later process substitution is
# ever parsed, but only if it really is early.
# -----------------------------------------------------------------------------
if [ -z "${BASH_VERSION:-}" ]; then
  echo "verify-requirement-adoption.sh requires bash (run it with bash, not sh/dash/zsh)" >&2
  exit 64  # EX_USAGE
fi

# macOS /bin/sh IS bash 3.2 in POSIX mode, so the BASH_VERSION guard above
# passes and process substitution is then a syntax error that bash reports and
# exits 0 on. Exit 0 is the single status the drain reads as "adopted,
# proceed", which made `sh verify-requirement-adoption.sh` a complete bypass
# for ANY repo. The file also used to ship non-executable, so `./script` failed
# with permission denied and `sh script` was the natural recovery.
if shopt -qo posix 2>/dev/null; then
  echo "verify-requirement-adoption.sh requires bash, not POSIX mode (you ran it as 'sh'; use 'bash verify-requirement-adoption.sh')" >&2
  exit 64
fi

set -euo pipefail

# -----------------------------------------------------------------------------
# The vocabulary, each written down exactly once.
# -----------------------------------------------------------------------------

# How a test says which requirement it verifies. THREE forms, because the
# release write-back scores two of them and a gate that recognized only one
# refused requirements this repo demonstrably verifies (MAJOR-1):
#   1. the comment form — `# @verifies REQ-N`, `// @verifies REQ-N`,
#      `/* @verifies REQ-N`, ` * @verifies REQ-N`, `-- @verifies REQ-N`,
#      `; @verifies REQ-N` — and ONLY as a comment: optional indentation, then
#      a COMMENT LEADER (`#`, `//`, `/*`, `*`, `--`, `;`, each repeatable), then
#      the token, all anchored at LINE START. Unanchored, any string containing
#      the token counted — `{"note": "@verifies REQ-7"}` in a fixture, or
#      `const s = "x @verifies REQ-7"` in a real test file (AB#640 security
#      round, BLOCKING-1). One annotation per line, therefore.
#   2. a bats declaration — `@test "REQ-N: ..."` — which is what produces the
#      TAP line `ok 12 REQ-N: ...` that record-verification.sh actually scores.
#   3. the same leading-id test name in the quoted-name frameworks —
#      `it("REQ-N: ...")`, `test('REQ-N: ...')`, `describe`, `specify` — as
#      the FIRST thing on its line (after indentation). It used to match
#      anywhere on a line, so `name = 'it("REQ-7: x")'` in a TOML fixture, or
#      the same call shape inside a string literal in a real test file, minted
#      evidence (AB#640 review round). Consequently a call that does not start
#      its line — `it.only(...)`, `await test(...)`, `x; it(...)` — is NOT
#      recognized; name such a test with a leader-prefixed `@verifies` comment.
# Forms 2 and 3 are anchored to a test DECLARATION rather than to any quoted
# string beginning `REQ-N:`: an assertion inside a test that merely mentions a
# requirement id must not mint evidence for it.
_ADOPT_ANNOTATION='^[[:space:]]*(#+|/{2,}|/\*+|\*+|-{2,}|;+)[[:space:]]*@verifies[[:space:]]+REQ-[0-9]+|^[[:space:]]*@test[[:space:]]+["'"'"']REQ-[0-9]+:|^[[:space:]]*(it|test|describe|specify)[[:space:]]*\([[:space:]]*["'"'"']REQ-[0-9]+:'

# Data and document extensions that are NEVER scanned, whatever the file is
# called. A name like `fixtures.test.json`, `test_data.yaml` or `NotesSpec.md`
# satisfies the test-file name contract, but none of them is a test: it is data
# a test reads, or prose. Matched case-insensitively (`-iname`), so `.MD` is
# not a loophole.
#
# This is a BLOCKLIST of six, and it means exactly that much. It matches the
# FINAL extension only, so `x.test.json.` (trailing dot), `test_data.yaml.bak`,
# `fixtures.test.jsonc`, `NotesSpec.markdown`, `NotesSpec.rst`, `.toml` and
# every other extension not listed ARE scanned. In such a file only a line that
# satisfies the grammar above counts — a leader-prefixed `# @verifies REQ-N`
# (which is also a Markdown/RST heading), a `* @verifies REQ-N` list item, or a
# line-start `it("REQ-N: ...")` — but those DO count. Moving to an extension
# ALLOWLIST would close that and is a policy decision, not made here.
_ADOPT_EXCLUDED_EXTS='json yaml yml md txt csv'

# Requirement ids are LENGTH-bounded, not merely shaped. `REQ-[0-9]+` with no
# bound accepted a 1.1-million-digit id as "well formed", which then flowed into
# the report and overflowed an argv (HIGH-3). 18 digits is far past any real id
# and safely inside every integer this ever compares.
_ADOPT_ID_RE='^REQ-[0-9]{1,18}$'
_ADOPT_ID_JQ='\AREQ-[0-9]{1,18}\z'

# Where the manifest lives, relative to the repo.
_ADOPT_MANIFEST_REL='.claude/requirements.json'

# Test roots used when the manifest declares none: every one of these that
# actually exists is scanned. A single hard-coded `tests` would refuse a repo
# for the crime of spelling its directory `test`, and a refusal that is really
# a spelling opinion is how a gate gets switched off. Newline-separated, like
# every other path list here, so the iteration never depends on word splitting.
_ADOPT_DEFAULT_ROOTS='tests
test
spec'

# A hostile manifest must not be able to turn this into thousands of
# subprocesses. Roots are read one jq call at a time (the only way a value
# carrying a newline cannot be mis-split), so their number is bounded.
_ADOPT_MAX_ROOTS=64

# -----------------------------------------------------------------------------
# Diagnostics. STDERR IS A CONTRACT: one line per message, printable characters
# only, every untrusted value bounded. san()/san_path() are the same guards
# scripts/governance-profile.sh carries, kept identical in behaviour on
# purpose — a second, subtly weaker sanitizer is worse than none, because it
# looks like the check is covered.
# -----------------------------------------------------------------------------

# san <string> — strip ALL of \000-\037 plus \177 (TAB, LF and CR included:
# those three are precisely what forges an extra line) and bound to 80
# characters, marking anything that was cut so a truncation can never be
# mistaken for the real value.
san() {
  local s cut
  s="$(printf '%s' "$1" | tr -d '\000-\037\177')"
  cut="$(printf '%s' "$s" | cut -c1-80)"
  if [ "${#s}" -gt "${#cut}" ]; then
    printf '%s...' "$cut"
  else
    printf '%s' "$cut"
  fi
}

# san_path <path> — same control-character guarantee, bounded from the LEFT: a
# path's informative end is its tail, and head-truncating one tells an operator
# nothing about which file was rejected.
san_path() {
  local s n
  s="$(printf '%s' "$1" | tr -d '\000-\037\177')"
  n=120
  if [ "${#s}" -gt "$n" ]; then
    printf '...%s' "$(printf '%s' "$s" | cut -c"$(( ${#s} - n + 1 ))-")"
  else
    printf '%s' "$s"
  fi
}

_adopt_quiet=0

# _adopt_announce — the channel that CANNOT be silenced: findings, the warn
# notice, the refusal. `--quiet` used to suppress these too, which deleted
# `adoption=warn`'s entire safety story (exit 0 and zero output, for a repo
# with no adoption at all) and silenced "name the missing adoption artifacts"
# in enforce mode as well.
#
# The assembled message is stripped of control characters — belt and braces, so
# a future caller that forgets san() on a new interpolation still cannot emit a
# second line — but it is NOT truncated: each message's untrusted parts were
# already bounded by san()/san_path() at the point the finding was made, and
# cutting the assembled line to 80 characters would remove the very path an
# operator has to go and create.
_adopt_announce() {
  printf '  drain[adoption]: %s\n' "$(printf '%s' "$*" | tr -d '\000-\037\177')" >&2
  return 0
}

# _adopt_say — informational only (the success line, provenance notes).
_adopt_say() {
  if [ "$_adopt_quiet" -eq 1 ]; then
    return 0
  fi
  _adopt_announce "$@"
  return 0
}

_adopt_usage() {
  echo "usage: verify-requirement-adoption.sh [--repo DIR] [--manifest PATH] [--quiet] [--print-manifest]" >&2
  exit 64
}

# A stop is NOT "adoption is fine". It is "this check could not reach an
# answer", and it stops the caller exactly like a refusal does.
_adopt_stop() {
  printf '  drain[adoption]: CANNOT DETERMINE — %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177')" >&2
  printf '  drain[adoption]: this is NOT "adoption is in place" — the drain stops\n' >&2
  exit 65
}

# _adopt_resolve_self <path> — the absolute, SYMLINK-RESOLVED path of this
# script. `BASH_SOURCE[0]` is whatever name the caller used, and bash does not
# resolve it; `pwd -P` resolves the directory it is reached THROUGH, not the
# script file itself. So a symlink at `<target>/scripts/verify-requirement-
# adoption.sh` pointing here made the harness root resolve to the TARGET, and
# the target's own `scripts/governance-profile.sh` was then executed — remote
# code execution plus an attacker-chosen severity (HIGH-2).
#
# No `realpath`/`readlink -f`: neither is on a stock macOS bash 3.2. The loop
# is bounded so a symlink cycle cannot spin forever.
#
# The link target is read BYTE-EXACT. `$(readlink ...)` strips every trailing
# newline, so a link to "decoy<LF>" resolved to a plain file "decoy" planted
# beside it — a regular file, so the loop stopped there, on the target's tree
# (AB#640 security round, MINOR-1). `-n` suppresses readlink's terminator (BSD
# and GNU alike) and the sentinel `x` protects the target's own trailing
# newlines from the substitution. Stripping "one terminator" instead is NOT
# portable: macOS readlink omits its terminator when the target already ends in
# a newline. The caller additionally proves the result IS the running file
# (`-ef`), so any resolution that stops early for a reason not foreseen here
# stops the check instead of choosing a tree.
_adopt_resolve_self() {
  local src="$1" dir target n=0
  while [ -L "$src" ]; do
    n=$((n + 1))
    if [ "$n" -gt 40 ]; then
      return 1
    fi
    target="$(readlink -n "$src" && printf x)" || return 1
    target="${target%x}"
    case "$target" in
      /*) src="$target" ;;
      *)
        dir="$(cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P)" || return 1
        src="$dir/$target"
        ;;
    esac
  done
  dir="$(cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s' "$dir" "$(basename -- "$src")"
}

# -----------------------------------------------------------------------------
# CLI
# -----------------------------------------------------------------------------
_adopt_repo="."
_adopt_manifest=""
_adopt_mode="check"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)
      [ "$#" -ge 2 ] || _adopt_usage
      _adopt_repo="$2"; shift 2 ;;
    --manifest)
      [ "$#" -ge 2 ] || _adopt_usage
      _adopt_manifest="$2"; shift 2 ;;
    --print-manifest) _adopt_mode="print-manifest"; shift ;;
    --quiet) _adopt_quiet=1; shift ;;
    -h|--help)
      sed -n '/^# Usage:/,/^# Exit:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "verify-requirement-adoption.sh: unknown argument '$1'" >&2; _adopt_usage ;;
  esac
done

type -P jq >/dev/null 2>&1 || _adopt_stop "jq is required to read the requirements manifest"

[ -d "$_adopt_repo" ] || _adopt_stop "--repo '$(san_path "$_adopt_repo")' is not a directory"
_adopt_repo_abs="$(cd -P -- "$_adopt_repo" 2>/dev/null && pwd -P)" \
  || _adopt_stop "--repo '$(san_path "$_adopt_repo")' could not be entered"

if [ -z "$_adopt_manifest" ]; then
  _adopt_manifest="$_adopt_repo_abs/$_ADOPT_MANIFEST_REL"
fi

# The manifest's own resolved location, used both to exclude it from the scan
# and to refuse a root that contains it. Its directory may legitimately not
# exist (an unadopted repo), which is not an error here.
_adopt_manifest_abs="$_adopt_manifest"
_adopt_manifest_dir_abs=""
if _adopt_md="$(cd -P -- "$(dirname -- "$_adopt_manifest")" 2>/dev/null && pwd -P)"; then
  _adopt_manifest_dir_abs="$_adopt_md"
  _adopt_manifest_abs="$_adopt_md/$(basename -- "$_adopt_manifest")"
fi

# The harness's OWN copy of the resolver, addressed from this script's REAL
# location. See _adopt_resolve_self for what goes wrong without the resolution.
_adopt_self="$(_adopt_resolve_self "${BASH_SOURCE[0]}")" \
  || _adopt_stop "this script's own path could not be resolved (symlink cycle?) — refusing to guess which tree the governance resolver should come from"
# The resolution must land on the file actually executing (same device and
# inode — `-ef` follows every link on the invoked path). Anything else means the
# walk stopped somewhere it should not have, and the tree it stopped in would be
# the one whose resolver runs.
[ "$_adopt_self" -ef "${BASH_SOURCE[0]}" ] \
  || _adopt_stop "this script's path resolved to $(san_path "$_adopt_self"), which is not the file being executed — refusing to guess which tree the governance resolver should come from"
_adopt_harness_root="$(cd -P -- "$(dirname -- "$_adopt_self")/.." 2>/dev/null && pwd -P)" \
  || _adopt_stop "the harness root could not be resolved from $(san_path "$_adopt_self")"
_adopt_resolver="$_adopt_harness_root/scripts/governance-profile.sh"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$_adopt_harness_root/home/hooks/jq-neutral.sh" ] \
  || . "$_adopt_harness_root/home/hooks/jq-neutral.sh"
# "Installed" is the neutral jq RUNNING, after the source (AB#1054); the plain
# presence check above stays first, before anything needs a tool of PATH.
{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || _adopt_stop "jq is required to read the requirements manifest (the jq on PATH does not run with HOME=/dev/null)"

# Running out of the tree being judged is LEGITIMATE and necessary — it is how
# the harness checks itself, and how any repo that vendors the harness checks
# its own. It is not, however, something to be quiet about: if a target supplied
# this script, it supplied everything. Report it so a caller can see which tree
# answered, and let the INVOCATION PATH (SKILL.md § 0 step 4 names the harness
# checkout's copy explicitly) be the control over which copy runs.
_adopt_harness_is_target=false
if [ "$_adopt_harness_root" = "$_adopt_repo_abs" ]; then
  _adopt_harness_is_target=true
fi

_adopt_tmpd="$(mktemp -d "${TMPDIR:-/tmp}/verify-requirement-adoption.XXXXXX" 2>/dev/null)" || _adopt_stop "could not create a temporary directory"
trap 'rm -rf "$_adopt_tmpd"' EXIT

# -----------------------------------------------------------------------------
# Findings. `missing` accumulates one operator-facing line per ABSENT adoption
# artifact; it is what the behaviour means by "name the missing adoption
# artifacts". Every entry is added through jq --arg, never by string assembly,
# so a hostile value cannot break the JSON it is reported in. Its size is
# bounded (one entry per guard, plus at most _ADOPT_MAX_ROOTS root findings), so
# it is the one list still held in a variable.
# -----------------------------------------------------------------------------
_adopt_missing='[]'
_adopt_add_missing() {
  _adopt_missing="$(jq -c --arg m "$1" '. + [$m]' <<<"$_adopt_missing")" \
    || _adopt_stop "a finding could not be recorded"
}

# -----------------------------------------------------------------------------
# The manifest. Read defensively, in the order that lets each failure say what
# is actually wrong instead of blaming the syntax for a permission problem.
# -----------------------------------------------------------------------------
_adopt_manifest_present=false
_adopt_manifest_usable=false

_adopt_read_manifest() {
  local values dups req_count bad dupids dup_rc names

  # A SYMLINKED manifest is refused before anything follows it — dangling or
  # not. Only the manifest's DIRECTORY is resolved for the scan's exclusions, so
  # a manifest whose bytes live elsewhere (`.claude/requirements.json ->
  # ../tests/manifest.test.js`) slipped past both the root-contains-manifest
  # refusal and the `! -path` exclusion, and the one real file was harvested as
  # its own evidence (AB#640 security round, BLOCKING-2). Refusing is simpler
  # and stronger than resolving: a governance declaration has no reason to live
  # anywhere but at its own path. (A HARD link has no path to compare; the scan
  # catches that one by inode — see `_adopt_scan`.)
  if [ -L "$_adopt_manifest" ]; then
    _adopt_manifest_present=true
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") is a symbolic link — refused: the manifest must be a regular file at its own path, or the file it points at can be harvested as its own evidence"
    return 0
  fi

  if [ ! -e "$_adopt_manifest" ]; then
    _adopt_add_missing "requirements manifest: no $(san_path "$_adopt_manifest") — declare the requirement ids this component verifies (see docs/requirement-adoption.md)"
    return 0
  fi
  _adopt_manifest_present=true

  if [ ! -f "$_adopt_manifest" ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") exists but is not a regular file"
    return 0
  fi
  if [ ! -r "$_adopt_manifest" ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") is not readable by this process"
    return 0
  fi
  if ! jq empty "$_adopt_manifest" >/dev/null 2>&1; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") is not valid JSON"
    return 0
  fi

  # EXACTLY ONE top-level JSON value, checked before any shape probe. `jq empty`
  # accepts a 0-byte or whitespace-only file — it contains no JSON value, so
  # nothing fails to parse — and every probe below would then pass vacuously.
  # The same count refuses a file holding several concatenated values, which jq
  # reads as a stream and of which only the last would be seen.
  if ! values="$(jq -s 'length' "$_adopt_manifest" 2>/dev/null)"; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") could not be counted as JSON values"
    return 0
  fi
  if [ "$values" -eq 0 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") is empty or holds no JSON value"
    return 0
  fi
  if [ "$values" -gt 1 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") holds $values top-level JSON values, not one — only the last would be read"
    return 0
  fi

  if ! jq -e 'type == "object"' "$_adopt_manifest" >/dev/null 2>&1; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") is valid JSON but not a JSON object"
    return 0
  fi

  # DUPLICATE KEYS. JSON permits them and jq keeps the LAST, while a reviewer,
  # a diff and a grep all see the FIRST — so a manifest can declare one set and
  # resolve to another while reviewing clean. Counted over jq's --stream event
  # sequence, which still contains both occurrences, off the CLOSE event a
  # container emits (path = its last child) together with scalar leaves, so a
  # key counts once whatever its value's shape.
  #
  # SCOPE, stated honestly: top-level keys and the keys directly inside each
  # `.requirements[]` element — exactly the two levels this script READS, and no
  # deeper. `{"requirements":[{"id":"REQ-1","meta":{"k":1,"k":2}}]}` therefore
  # passes. That is correct while nothing reads `meta`, and becomes a real hole
  # the moment a consumer does (AB#647 is the first candidate): widen the depth
  # here IN THE SAME CHANGE that starts reading a nested field, because a
  # duplicate in a field somebody acts on is a silent downgrade again. Array
  # INDICES are deliberately not counted, so a manifest that legitimately
  # repeats a value in some other array is not refused.
  #
  # Keys are base64'd into the line before counting: a JSON key may contain a
  # tab or a newline, which would otherwise split one key across two "lines"
  # and make the count meaningless. Counting is `sort | uniq -d`, i.e. O(n log
  # n) in an external sort rather than a persistent jq object update — the
  # quadratic accumulator is what let a 5 MB declaration hang the resolver, and
  # any target repo this is pointed at can hand us such a file.
  if ! dups="$(jq -rn --stream '
        def occ($depth): select((length == 2 and (.[0]|length) == $depth)
                             or (length == 1 and (.[0]|length) == $depth + 1));
        inputs as $e
        | ($e | occ(1) | "top\t" + ((.[0][0]|tostring)|@base64)),
          ($e | occ(3) | select(.[0][0] == "requirements")
              | "requirements[" + (.[0][1]|tostring) + "]\t" + ((.[0][2]|tostring)|@base64))
      ' "$_adopt_manifest" 2>/dev/null | LC_ALL=C sort | uniq -d)"; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") could not be scanned for duplicate keys"
    return 0
  fi
  if [ -n "$dups" ]; then
    names="$(printf '%s\n' "$dups" | head -5 \
      | jq -rRs 'split("\n") | map(select(length > 0) | split("\t") | .[0] + "." + (.[1]|@base64d)) | join(", ")' 2>/dev/null)" || names="?"
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") has duplicate key(s) [$(san "$names")] — the last occurrence silently wins, so the file does not read the way it resolves"
    return 0
  fi

  if ! jq -e 'has("requirements") and (.requirements | type == "array")' "$_adopt_manifest" >/dev/null 2>&1; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") has no 'requirements' array — it must list the requirement ids this component verifies"
    return 0
  fi

  # Guarded rather than assumed: the array was just proved to exist, so this
  # cannot fail — and an unguarded `x="$(f)"` under `set -e` is the exact shape
  # that turns an impossible case into an uncontrolled crash with an
  # undocumented exit status.
  req_count="$(jq -r '.requirements | length' "$_adopt_manifest" 2>/dev/null)" || req_count=""
  case "$req_count" in
    ''|*[!0-9]*)
      _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") — the 'requirements' array could not be counted"
      return 0 ;;
  esac
  if [ "$req_count" -eq 0 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") declares no requirements — an empty manifest is the state this check exists to catch, never the state that passes it"
    return 0
  fi

  # Every entry must be an object with a string `id` of REQ-<1..18 digits>.
  # \A and \z rather than ^ and $: Oniguruma's $ also matches before a trailing
  # newline, so "REQ-1\n" would pass a ^...$ test and then carry a newline into
  # every set comparison and every message below. The DIGIT BOUND is the other
  # half: shape alone accepted a 1.1-million-digit id (HIGH-3).
  #
  # jq's `or` short-circuits, which is load-bearing — `.value.id` on a
  # non-object element would otherwise abort the whole program.
  bad="$(jq -r --arg re "$_ADOPT_ID_JQ" '
      [ .requirements
        | to_entries[]
        | select( (.value | type) != "object"
                  or (.value.id | type) != "string"
                  or ((.value.id | test($re)) | not) )
        | .key ] | length' "$_adopt_manifest" 2>/dev/null)" || bad=""
  if [ -z "$bad" ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") could not be checked for well-formed entries"
    return 0
  fi
  if [ "$bad" -gt 0 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") has $bad entr(y/ies) in 'requirements' that are not an object with a string 'id' of the form REQ-<up to 18 digits>"
    return 0
  fi

  dup_rc=0
  dupids="$(jq -r '[.requirements[].id] | group_by(.) | map(select(length > 1) | .[0]) | join(", ")' \
    "$_adopt_manifest" 2>/dev/null)" || dup_rc=$?
  if [ "$dup_rc" -ne 0 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") — the declared ids could not be read back (jq exit $dup_rc)"
    return 0
  fi
  if [ -n "$dupids" ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") declares duplicate requirement id(s) [$(san "$dupids")]"
    return 0
  fi

  _adopt_manifest_usable=true
  return 0
}

# -----------------------------------------------------------------------------
# Test roots. Declared in the manifest (optional) and therefore UNTRUSTED.
#
# Each root is read with its OWN jq call, by index. A single
# `jq -r '.test_roots[]'` piped into `read` could not work: `read` consumes a
# newline as its delimiter and drops a NUL outright, so `["tests\n.claude"]`
# arrived as TWO roots — pulling `.claude` (where the manifest lives) into the
# scan — while a reviewer, a diff and a grep all saw one. That is exactly "the
# file does not read the way it resolves", transplanted from duplicate keys onto
# test_roots (AB#640 security round, MEDIUM-3). The control-character check is
# now made IN JQ, before the value can reach a shell construct that mangles it.
#
# An invalid root is a NAMED finding, never a silently dropped one — dropping it
# would shrink the scanned surface to nothing and read as "no annotations",
# which is the wrong direction to be wrong in quietly.
# -----------------------------------------------------------------------------
_adopt_roots=''          # newline-separated, repo-relative, validated
_adopt_roots_abs=''      # newline-separated, resolved absolute, validated
_adopt_roots_declared=false

# _adopt_accept_root <relative> <resolved-abs> — the checks that apply to a
# declared root AND to a default one.
_adopt_accept_root() {
  local rel="$1" abs="$2" other

  # Containment against the RESOLVED path, so a root reached through a symlink
  # cannot point the scan at a tree outside the repo (and then report its
  # annotations as this repo's evidence).
  case "$abs" in
    "$_adopt_repo_abs"|"$_adopt_repo_abs"/*) ;;
    *) _adopt_add_missing "requirements manifest: declared test root '$(san_path "$rel")' resolves outside the repo"; return 1 ;;
  esac

  # The evidence must not live inside the thing it is evidence for. A root that
  # CONTAINS the manifest lets the manifest be harvested as its own proof — the
  # `test_roots: ["."]` shape that reported `adopted: true` for a repo holding
  # exactly one file (HIGH-4). Refused by name rather than silently skipped.
  if [ -n "$_adopt_manifest_dir_abs" ]; then
    case "$_adopt_manifest_dir_abs" in
      "$abs"|"$abs"/*)
        _adopt_add_missing "requirements manifest: declared test root '$(san_path "$rel")' contains the manifest $(san_path "$_adopt_manifest_abs") — the evidence may not live inside the file it is evidence for"
        return 1 ;;
    esac
  fi

  while IFS= read -r other; do
    [ -n "$other" ] || continue
    if [ "$other" = "$abs" ]; then
      _adopt_add_missing "requirements manifest: test root '$(san_path "$rel")' is declared twice (it would double-count its own evidence)"
      return 1
    fi
    case "$abs" in
      "$other"/*)
        _adopt_add_missing "requirements manifest: test root '$(san_path "$rel")' is nested inside another declared root (it would double-count its own evidence)"
        return 1 ;;
    esac
    case "$other" in
      "$abs"/*)
        _adopt_add_missing "requirements manifest: test root '$(san_path "$rel")' contains another declared root (it would double-count its own evidence)"
        return 1 ;;
    esac
  done <<<"$_adopt_roots_abs"

  _adopt_roots="${_adopt_roots}${rel}
"
  _adopt_roots_abs="${_adopt_roots_abs}${abs}
"
  return 0
}

_adopt_collect_roots() {
  local i count root abs

  if [ "$_adopt_manifest_usable" = true ] \
     && jq -e 'has("test_roots")' "$_adopt_manifest" >/dev/null 2>&1; then
    if ! jq -e '.test_roots | (type == "array") and (length > 0) and (map(type == "string") | all)' \
         "$_adopt_manifest" >/dev/null 2>&1; then
      _adopt_add_missing "requirements manifest: 'test_roots' must be a non-empty array of relative directory paths"
      return 0
    fi
    count="$(jq -r '.test_roots | length' "$_adopt_manifest" 2>/dev/null)" || count=""
    case "$count" in
      ''|*[!0-9]*)
        _adopt_add_missing "requirements manifest: 'test_roots' could not be counted"
        return 0 ;;
    esac
    if [ "$count" -gt "$_ADOPT_MAX_ROOTS" ]; then
      _adopt_add_missing "requirements manifest: 'test_roots' declares $count roots, more than the limit of $_ADOPT_MAX_ROOTS"
      return 0
    fi
    _adopt_roots_declared=true
    i=0
    while [ "$i" -lt "$count" ]; do
      # The shape test happens IN JQ, on the value as the parser sees it: only
      # printable ASCII (0x20-0x7e), nothing else. That refuses NUL, LF, CR,
      # TAB and ESC before any shell construct can swallow or split them. It
      # also refuses a non-ASCII directory name — a deliberate narrowing: a
      # path this gate cannot echo safely in a diagnostic is a path it refuses
      # rather than one it guesses about.
      #
      # `explode | all(...)` on CODEPOINTS, not a regex. The first version wrote
      # the class as `test("\\A[\\u0020-\\u007e]+\\z")`, which silently did
      # something else entirely: jq's own string parser turns `\\u` into a
      # literal backslash-u, and Oniguruma has no `\uXXXX` escape (it spells
      # that `\x{..}`), so the class degraded to `[u0020-u007e]` — i.e. roughly
      # the range `0`-`u`. "tests" matched; "link/sub" and "." did NOT, because
      # `/` (0x2f) and `.` (0x2e) sit below `0` (0x30). The guard was therefore
      # refusing perfectly ordinary roots while believing it was checking for
      # control characters. Codepoint arithmetic cannot be misread that way.
      if ! jq -e --argjson i "$i" \
           '.test_roots[$i] | (length > 0) and (explode | all(. >= 32 and . <= 126))' \
           "$_adopt_manifest" >/dev/null 2>&1; then
        _adopt_add_missing "requirements manifest: 'test_roots' entry $i is empty, or carries a control character or a non-ASCII byte — a root this gate cannot safely name is refused, not guessed at"
        i=$((i + 1))
        continue
      fi
      root="$(jq -r --argjson i "$i" '.test_roots[$i]' "$_adopt_manifest" 2>/dev/null)" || root=""
      i=$((i + 1))
      # Belt for the jq check above (and for anything a future edit adds here).
      case "$root" in
        '') _adopt_add_missing "requirements manifest: 'test_roots' contains an empty path"; continue ;;
        *[[:cntrl:]]*) _adopt_add_missing "requirements manifest: 'test_roots' contains a path with a control character"; continue ;;
        /*) _adopt_add_missing "requirements manifest: test root '$(san_path "$root")' is absolute — roots are relative to the repo"; continue ;;
        '..'|'../'*|*/../*|*/..) _adopt_add_missing "requirements manifest: test root '$(san_path "$root")' escapes the repo with '..'"; continue ;;
      esac
      if [ ! -d "$_adopt_repo_abs/$root" ]; then
        _adopt_add_missing "requirements manifest: declared test root '$(san_path "$root")' is not a directory in this repo"
        continue
      fi
      abs="$(cd -P -- "$_adopt_repo_abs/$root" 2>/dev/null && pwd -P)" || abs=""
      if [ -z "$abs" ]; then
        _adopt_add_missing "requirements manifest: declared test root '$(san_path "$root")' could not be resolved"
        continue
      fi
      _adopt_accept_root "$root" "$abs" || true
    done
    return 0
  fi

  while IFS= read -r root; do
    [ -n "$root" ] || continue
    if [ -d "$_adopt_repo_abs/$root" ]; then
      abs="$(cd -P -- "$_adopt_repo_abs/$root" 2>/dev/null && pwd -P)" || abs=""
      if [ -n "$abs" ]; then
        _adopt_accept_root "$root" "$abs" || true
      fi
    fi
  done <<<"$_ADOPT_DEFAULT_ROOTS"
  return 0
}

# -----------------------------------------------------------------------------
# The scan.
#
# ONE find pass, into a NUL-delimited candidate list, so that (a) the find
# failure and the grep result are distinguishable, and (b) a filename
# containing a space or a newline is never word-split.
#
# Candidates are TEST FILES ONLY, by name, and never `.git/`, `.claude/` or the
# manifest itself — see the HIGH-4 note in the header for the single-file
# "the manifest is its own evidence" bypass that makes all three necessary.
#
# INCOMPLETENESS IS DIAGNOSED, not folded into "no annotations". A previous
# version discarded grep's status with a comment claiming per-file granularity
# that a pipeline does not provide: one unreadable subdirectory made the whole
# harvest read as zero, and the operator was then told "no test carries an
# annotation" — a message they could plausibly "fix" by editing the manifest
# (AB#640 security round, LOW-1). Incompleteness is now measured from find's own
# exit status plus an explicit readability check on every candidate, both of
# which are unambiguous, and it is reported separately. grep's status is still
# not consulted: `xargs` collapses "no match" (1) and "error" (2) into 123, so
# it cannot tell them apart and must not pretend to.
# -----------------------------------------------------------------------------
_adopt_scan_incomplete=false
_adopt_unreadable_candidates=0
_adopt_candidate_count=0
_adopt_matched_count=0

_adopt_scan() {
  local n=0 root f ext find_rc=0 aliased=""
  local dirs=() excl=()
  while IFS= read -r root; do
    [ -n "$root" ] || continue
    dirs[n]="$root"
    n=$((n + 1))
  done <<<"$_adopt_roots_abs"

  # `! \( -iname '*.json' -o -iname '*.yaml' ... \)`, built from the one list.
  for ext in $_ADOPT_EXCLUDED_EXTS; do
    if [ "${#excl[@]}" -gt 0 ]; then
      excl[${#excl[@]}]='-o'
    fi
    excl[${#excl[@]}]='-iname'
    excl[${#excl[@]}]="*.$ext"
  done

  : >"$_adopt_tmpd/list0"
  : >"$_adopt_tmpd/matched0"
  : >"$_adopt_tmpd/ids"

  if [ "$n" -eq 0 ]; then
    return 0
  fi

  # `dirs` is expanded as ${dirs[@]+"${dirs[@]}"}: bash 3.2 treats a bare
  # ${arr[@]} on an EMPTY array as an unbound variable under `set -u`.
  # `.git` and `.claude` are PRUNED by directory name, not excluded by a
  # `! -path '*/.claude/*'` glob. The glob form matched the ABSOLUTE path, and
  # this harness's own worktrees live under `<repo>/.claude/worktrees/...` — so
  # the exclusion matched the path PREFIX and silently excluded the entire tree,
  # reporting `candidate_test_file_count: 0` for a fully adopted repo. `-prune`
  # only ever applies to directories found BELOW a start point, which is the
  # scope actually intended.
  #
  # Not pruned, and said rather than implied: vendored trees (`node_modules`,
  # `vendor`, `.venv`) are still walked. Importing a dependency's test files as
  # this repo's evidence would need that dependency to name ids in this repo's
  # REQ-NNN convention, so it is a cost-and-noise question rather than a bypass;
  # a repo with a large vendor tree should declare narrower `test_roots`.
  #
  # A name that satisfies the test-file contract is still never scanned when
  # its extension is a data/doc one (`_ADOPT_EXCLUDED_EXTS`). The list is never
  # empty, so `excl` always holds at least one `-iname` primary.
  find ${dirs[@]+"${dirs[@]}"} \
    \( -type d \( -name '.git' -o -name '.claude' \) -prune \) -o \
    \( -type f \
       ! -path "$_adopt_manifest_abs" \
       ! \( "${excl[@]}" \) \
       \( -name '*.bats' -o -name '*_test.*' -o -name '*.test.*' \
          -o -name 'test_*' -o -name '*_spec.*' -o -name '*.spec.*' \
          -o -name '*Test.*' -o -name '*Tests.*' -o -name '*Spec.*' \) \
       -print0 \) >"$_adopt_tmpd/list0" 2>/dev/null || find_rc=$?
  if [ "$find_rc" -ne 0 ]; then
    _adopt_scan_incomplete=true
  fi

  while IFS= read -r -d '' f; do
    _adopt_candidate_count=$((_adopt_candidate_count + 1))
    if [ ! -r "$f" ]; then
      _adopt_unreadable_candidates=$((_adopt_unreadable_candidates + 1))
      _adopt_scan_incomplete=true
    fi
    # The manifest, reached under ANOTHER NAME — a hard link, which no path
    # comparison can see (a symlinked manifest is refused before the scan, and
    # find does not follow a symlinked candidate). Same device and inode is
    # the same bytes: the manifest would be its own evidence again.
    if [ -z "$aliased" ] && [ -e "$_adopt_manifest" ] && [ "$f" -ef "$_adopt_manifest" ]; then
      aliased="$f"
    fi
  done <"$_adopt_tmpd/list0"

  if [ -n "$aliased" ]; then
    _adopt_add_missing "requirement-annotated tests: test file $(san_path "$aliased") is the manifest itself (the same file under another name) — the evidence may not be the file it is evidence for"
  fi

  if [ ! -s "$_adopt_tmpd/list0" ]; then
    return 0
  fi

  # `--null` makes grep delimit its -l output with NUL, so the matched list is
  # as safe as the candidate list. Every path here is ABSOLUTE (the roots are
  # resolved), so no filename out of the target tree can be read as an option.
  xargs -0 grep --null -lE "$_ADOPT_ANNOTATION" -- <"$_adopt_tmpd/list0" \
    >"$_adopt_tmpd/matched0" 2>/dev/null || true
  xargs -0 grep -hoE "$_ADOPT_ANNOTATION" -- <"$_adopt_tmpd/list0" 2>/dev/null \
    | grep -oE 'REQ-[0-9]{1,18}' | LC_ALL=C sort -u >"$_adopt_tmpd/ids" || true

  while IFS= read -r -d '' f; do
    _adopt_matched_count=$((_adopt_matched_count + 1))
  done <"$_adopt_tmpd/matched0"

  return 0
}

# _adopt_files_json <dest> — the matched file list, as a JSON array.
#
# Known, deliberate imprecision: the NUL stream is converted to newlines for
# jq, because jq 1.6 has no --raw-input0 and cannot carry a NUL through raw
# input. A filename containing a NEWLINE therefore appears as two entries in
# this REPORT field. It does not affect any decision: `annotated_test_count` is
# counted off the NUL stream in the shell, and the id set is derived from file
# CONTENT.
_adopt_files_json() {
  tr '\0' '\n' <"$_adopt_tmpd/matched0" | LC_ALL=C sort \
    | jq -Rn '[inputs | select(length > 0)]' >"$1"
}

# -----------------------------------------------------------------------------
# --print-manifest — the regeneration aid. It resolves no posture and enforces
# nothing; it renders what the CURRENT annotations say, for a human to read and
# commit. `component` is deliberately omitted rather than guessed from the
# directory name: a worktree is named after its work item, and a manifest that
# silently claims the wrong component is worse than one that is incomplete.
# -----------------------------------------------------------------------------
if [ "$_adopt_mode" = "print-manifest" ]; then
  _adopt_read_manifest
  _adopt_collect_roots
  _adopt_scan
  jq -n \
    --rawfile roots <(printf '%s' "$_adopt_roots") \
    --rawfile ids "$_adopt_tmpd/ids" \
    '{ "//": "Generated by scripts/verify-requirement-adoption.sh --print-manifest. Add \"component\", review, and commit.",
       test_roots: ($roots | split("\n") | map(select(length > 0))),
       requirements: ($ids | split("\n") | map(select(length > 0) | {id: .})) }' \
    || _adopt_stop "the derived manifest could not be rendered"
  exit 0
fi

# -----------------------------------------------------------------------------
# The posture. Severity comes from here and nowhere else.
# -----------------------------------------------------------------------------
[ -f "$_adopt_resolver" ] \
  || _adopt_stop "the governance resolver $(san_path "$_adopt_resolver") is missing — the adoption severity cannot be resolved"

_adopt_rc=0
_adopt_posture="$(bash "$_adopt_resolver" --repo "$_adopt_repo_abs" 2>"$_adopt_tmpd/resolver.err")" || _adopt_rc=$?
if [ "$_adopt_rc" -ne 0 ]; then
  _adopt_stop "the governance posture of $(san_path "$_adopt_repo_abs") could not be resolved (governance-profile.sh exit $_adopt_rc): $(san "$(cat "$_adopt_tmpd/resolver.err")")"
fi

# The resolver ANSWERED, checked explicitly: a delegate replaced by `exit 0`
# with empty output would otherwise hand back an empty severity, which the case
# below would have to interpret — and any interpretation of "no answer" is a
# guess about how governed a repo is.
_adopt_severity="$(jq -r '.dials.adoption.value // empty' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_severity=""
_adopt_severity_source="$(jq -r '.dials.adoption.source // empty' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_severity_source=""
_adopt_severity_prescribed="$(jq -r '.dials.adoption.profile_value // empty' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_severity_prescribed=""
_adopt_severity_deviation="$(jq -r 'if (.dials.adoption.deviation // false) then "true" else "false" end' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_severity_deviation="false"
_adopt_profile="$(jq -r '.profile // empty' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_profile=""
_adopt_rung="$(jq -r '.rung // empty' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_rung=""
jq -c '.warnings // []' <<<"$_adopt_posture" >"$_adopt_tmpd/posture-warnings.json" 2>/dev/null \
  || printf '[]' >"$_adopt_tmpd/posture-warnings.json"

# A value read out of ANOTHER program's JSON is normalised before it is handed
# back to jq as `--argjson`. `jq -r ... <<<""` emits NOTHING and exits 0 (there
# is no last value to print), so an unanswering resolver left this as the empty
# string and the report builder then died on "invalid JSON text passed to
# --argjson" — an undocumented crash path rather than a named stop. The severity
# guard below catches that case today, but a guard that is the only thing
# standing between an empty variable and a crash is one bad edit from being so.
case "$_adopt_severity_deviation" in
  true|false) ;;
  *) _adopt_severity_deviation="false" ;;
esac

case "$_adopt_severity" in
  enforce|warn) ;;
  *) _adopt_stop "governance-profile.sh returned no 'adoption' dial for $(san_path "$_adopt_repo_abs") (got '$(san "$_adopt_severity")') — refusing to guess whether adoption is enforced" ;;
esac

# -----------------------------------------------------------------------------
# Run the check.
# -----------------------------------------------------------------------------
_adopt_read_manifest
_adopt_collect_roots

if [ -z "$(printf '%s' "$_adopt_roots" | tr -d '[:space:]')" ]; then
  _adopt_add_missing "requirement-annotated tests: no usable test root (looked for $(printf '%s' "$_ADOPT_DEFAULT_ROOTS" | tr '\n' ' ')) — declare 'test_roots' in $(san_path "$_adopt_manifest")"
fi

_adopt_scan

if [ "$_adopt_matched_count" -eq 0 ]; then
  if [ "$_adopt_scan_incomplete" = true ]; then
    _adopt_add_missing "requirement-annotated tests: the test-file scan DID NOT COMPLETE (${_adopt_unreadable_candidates} unreadable candidate file(s); a directory may also be unreadable), so the annotation count cannot be trusted — this is not evidence that the suite names no requirement"
  else
    _adopt_add_missing "requirement-annotated tests: none of the ${_adopt_candidate_count} test file(s) under the scanned root(s) names a requirement (expected '@verifies REQ-NNN', or a test declared as 'REQ-NNN: <assertion>')"
  fi
elif [ "$_adopt_scan_incomplete" = true ]; then
  _adopt_add_missing "requirement-annotated tests: the test-file scan did not complete (${_adopt_unreadable_candidates} unreadable candidate file(s)), so the ${_adopt_matched_count} file(s) found may be an undercount"
fi

# Set comparisons, done on sorted id lists. Both id sets have already been
# constrained to REQ-<1..18 digits> — by the manifest's own test() and by the
# scan's grep — so neither can carry a separator or a control character into
# `comm`, and the re-grep below is the belt that keeps it true if either source
# is ever loosened.
#
# LC_ALL=C on BOTH the sort and the comm. comm silently produces nonsense when
# its inputs are not sorted the way IT collates, and a locale that ignores
# punctuation orders 'REQ-1' against 'REQ-10' differently from the C locale —
# which would make requirements appear and disappear from these sets depending
# on the operator's environment.
: >"$_adopt_tmpd/declared"
if [ "$_adopt_manifest_usable" = true ]; then
  jq -r '.requirements[].id' "$_adopt_manifest" 2>/dev/null \
    | grep -E "$_ADOPT_ID_RE" | LC_ALL=C sort -u >"$_adopt_tmpd/declared" || true
fi
grep -E "$_ADOPT_ID_RE" "$_adopt_tmpd/ids" | LC_ALL=C sort -u >"$_adopt_tmpd/annotated" || true

LC_ALL=C comm -23 "$_adopt_tmpd/declared" "$_adopt_tmpd/annotated" >"$_adopt_tmpd/unmapped" \
  || _adopt_stop "the declared-vs-annotated comparison failed"
LC_ALL=C comm -13 "$_adopt_tmpd/declared" "$_adopt_tmpd/annotated" >"$_adopt_tmpd/undeclared" \
  || _adopt_stop "the annotated-vs-declared comparison failed"

# Every list that can be LARGE goes to a FILE and reaches jq through
# --slurpfile/--rawfile. Passing these as `--argjson` put a megabyte of
# attacker-chosen data on the report builder's ARGV, which overflowed ARG_MAX
# and crashed with an undocumented status, no report and no named message
# (HIGH-3). Only bounded scalars are argv now.
jq -Rn '[inputs | select(length > 0)]' <"$_adopt_tmpd/unmapped" >"$_adopt_tmpd/unmapped.json" \
  || _adopt_stop "the unmapped-requirement list could not be rendered"
jq -Rn '[inputs | select(length > 0)]' <"$_adopt_tmpd/undeclared" >"$_adopt_tmpd/undeclared.json" \
  || _adopt_stop "the undeclared-requirement list could not be rendered"
printf '%s' "$_adopt_roots" | jq -Rn '[inputs | select(length > 0)]' >"$_adopt_tmpd/roots.json" \
  || _adopt_stop "the test-root list could not be rendered"
printf '%s' "$_adopt_missing" >"$_adopt_tmpd/missing.json"
_adopt_files_json "$_adopt_tmpd/files.json" \
  || _adopt_stop "the annotated-file list could not be rendered"

_adopt_declared_n="$(wc -l <"$_adopt_tmpd/declared" | tr -d '[:space:]')" \
  || _adopt_stop "the declared-requirement count could not be taken"
_adopt_annotated_n="$(wc -l <"$_adopt_tmpd/annotated" | tr -d '[:space:]')" \
  || _adopt_stop "the annotated-requirement count could not be taken"
_adopt_missing_n="$(jq -r 'length' "$_adopt_tmpd/missing.json")" \
  || _adopt_stop "the finding count could not be taken"
_adopt_unmapped_n="$(jq -r 'length' "$_adopt_tmpd/unmapped.json")" \
  || _adopt_stop "the unmapped-requirement count could not be taken"
_adopt_undeclared_n="$(jq -r 'length' "$_adopt_tmpd/undeclared.json")" \
  || _adopt_stop "the undeclared-requirement count could not be taken"

_adopt_adopted=false
if [ "$_adopt_missing_n" -eq 0 ] && [ "$_adopt_unmapped_n" -eq 0 ] \
   && [ "$_adopt_undeclared_n" -eq 0 ] && [ "$_adopt_scan_incomplete" != true ]; then
  _adopt_adopted=true
fi

_adopt_enforced=false
if [ "$_adopt_severity" = "enforce" ]; then
  _adopt_enforced=true
fi

jq -n \
  --arg repo "$_adopt_repo_abs" \
  --arg manifest "$_adopt_manifest_abs" \
  --arg harness_root "$_adopt_harness_root" \
  --arg adoption "$_adopt_severity" \
  --arg adoption_source "$_adopt_severity_source" \
  --arg adoption_profile_value "$_adopt_severity_prescribed" \
  --arg profile "$_adopt_profile" \
  --arg rung "$_adopt_rung" \
  --argjson adoption_deviation "$_adopt_severity_deviation" \
  --argjson harness_is_target "$_adopt_harness_is_target" \
  --argjson manifest_present "$_adopt_manifest_present" \
  --argjson manifest_usable "$_adopt_manifest_usable" \
  --argjson roots_declared "$_adopt_roots_declared" \
  --argjson scan_incomplete "$_adopt_scan_incomplete" \
  --argjson unreadable_candidate_count "$_adopt_unreadable_candidates" \
  --argjson candidate_test_file_count "$_adopt_candidate_count" \
  --argjson annotated_test_count "$_adopt_matched_count" \
  --argjson declared_requirement_count "${_adopt_declared_n:-0}" \
  --argjson annotated_requirement_count "${_adopt_annotated_n:-0}" \
  --argjson adopted "$_adopt_adopted" \
  --argjson enforced "$_adopt_enforced" \
  --slurpfile test_roots "$_adopt_tmpd/roots.json" \
  --slurpfile unmapped_requirements "$_adopt_tmpd/unmapped.json" \
  --slurpfile undeclared_requirements "$_adopt_tmpd/undeclared.json" \
  --slurpfile missing "$_adopt_tmpd/missing.json" \
  --slurpfile annotated_files "$_adopt_tmpd/files.json" \
  --slurpfile posture_warnings "$_adopt_tmpd/posture-warnings.json" \
  '{ repo: $repo,
     manifest: $manifest,
     harness_root: $harness_root,
     harness_is_target: $harness_is_target,
     adoption: $adoption,
     adoption_source: $adoption_source,
     adoption_profile_value: $adoption_profile_value,
     adoption_deviation: $adoption_deviation,
     profile: $profile,
     rung: $rung,
     posture_warnings: $posture_warnings[0],
     manifest_present: $manifest_present,
     manifest_usable: $manifest_usable,
     test_roots: $test_roots[0],
     test_roots_declared: $roots_declared,
     scan_incomplete: $scan_incomplete,
     unreadable_candidate_count: $unreadable_candidate_count,
     candidate_test_file_count: $candidate_test_file_count,
     annotated_test_count: $annotated_test_count,
     annotated_files: $annotated_files[0],
     declared_requirement_count: $declared_requirement_count,
     annotated_requirement_count: $annotated_requirement_count,
     unmapped_requirements: $unmapped_requirements[0],
     undeclared_requirements: $undeclared_requirements[0],
     missing: $missing[0],
     adopted: $adopted,
     enforced: $enforced }' \
  || _adopt_stop "the adoption report could not be rendered"

# Running out of the tree under judgement is legitimate but never silent.
if [ "$_adopt_harness_is_target" = true ]; then
  _adopt_say "note: the harness and the target are the same tree ($(san_path "$_adopt_harness_root")) — this is the self-check; when judging ANOTHER repo, invoke the harness checkout's copy explicitly (SKILL.md § 0 step 4)"
fi

if [ "$_adopt_adopted" = true ]; then
  _adopt_say "$(san_path "$_adopt_repo_abs"): ${_adopt_declared_n} requirement(s) declared, all named by annotated tests (${_adopt_matched_count} of ${_adopt_candidate_count} test file(s))"
  exit 0
fi

# Name what is absent. This is the half of the behaviour that makes a refusal
# actionable rather than an obstacle: an operator must be able to read the
# message and know which artifact to produce. It goes through _adopt_announce,
# which --quiet cannot silence.
while IFS= read -r _adopt_line; do
  [ -n "$_adopt_line" ] || continue
  _adopt_announce "  - $_adopt_line"
done < <(jq -r '.[]' "$_adopt_tmpd/missing.json")

if [ "$_adopt_unmapped_n" -gt 0 ]; then
  _adopt_announce "  - ${_adopt_unmapped_n} declared requirement(s) that no test names: $(san "$(tr '\n' ' ' <"$_adopt_tmpd/unmapped")")"
fi
if [ "$_adopt_undeclared_n" -gt 0 ]; then
  _adopt_announce "  - ${_adopt_undeclared_n} requirement(s) named by tests but absent from the manifest (the manifest has gone stale): $(san "$(tr '\n' ' ' <"$_adopt_tmpd/undeclared")")"
fi

# WHERE `warn` CAME FROM changes what it means, so it changes what is said. A
# profile that PRESCRIBES warn is the declared adoption phase. An override that
# sets warn BELOW the profile's prescribed enforce is a single-dial downgrade of
# a stricter repo — calling that "the declared adoption phase" was false on both
# halves for an R3 repo carrying {"dials":{"adoption":"warn"}} (MEDIUM-2).
if [ "$_adopt_severity" = "warn" ]; then
  if [ "$_adopt_severity_deviation" = "true" ]; then
    _adopt_announce "adoption is INCOMPLETE, and adoption=warn here is an OVERRIDE below the '$(san "$_adopt_profile")' profile's prescribed '$(san "$_adopt_severity_prescribed")' (rung $(san "$_adopt_rung")) — announced, not refused. This is NOT a declared adoption phase: it is a single-dial downgrade of a stricter repo, and it is a deviation the batch gate must present."
  else
    _adopt_announce "adoption is INCOMPLETE, and the '$(san "$_adopt_profile")' profile prescribes adoption=warn (rung $(san "$_adopt_rung")) — announced, not refused. This is the declared adoption phase; it is a rung somebody renews, not one a repo quietly stays on."
  fi
  while IFS= read -r _adopt_line; do
    [ -n "$_adopt_line" ] || continue
    _adopt_announce "  posture: $_adopt_line"
  done < <(jq -r '.[]' "$_adopt_tmpd/posture-warnings.json")
  exit 0
fi

_adopt_announce "adoption is INCOMPLETE and the resolved posture is adoption=enforce ('$(san "$_adopt_profile")', rung $(san "$_adopt_rung")) — the governed work is REFUSED"
# The hint names the copy that RAN, absolutely. The cwd-relative spelling it
# used to print is the one SKILL.md forbids: from the target's root it runs the
# target's own copy, from anywhere else it is 127.
_adopt_announce "regenerate a starting manifest with: bash \"$_adopt_self\" --repo <dir> --print-manifest"
exit 3
