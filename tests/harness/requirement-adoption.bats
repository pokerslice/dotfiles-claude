#!/usr/bin/env bats
# @verifies REQ-636
#
# AB#640 — scripts/verify-requirement-adoption.sh, the adoption gate.
#
# THE HOLE THIS CLOSES. "Adopt the requirement-mapped verification model" was
# prose in an onboarding document, and prose is not a control: an agent that
# skipped it produced output indistinguishable from one that followed it. A repo
# with no requirements manifest, or with a suite whose tests name no
# requirement, drained exactly like a repo that had both — the harness just
# quietly minted evidence nothing could be traced back to.
#
# So the properties under test are not "the checker prints JSON". They are the
# ways an adoption claim can be hollow:
#
#   1. nothing declared, or nothing named, reading as "nothing to check,
#      proceed" — emptiness passing the check that exists to catch emptiness;
#   2. a manifest that cannot be read (absent, a directory, unreadable,
#      unparseable, hostile, oversized) being SKIPPED rather than refused;
#   3. severity coming from a flag, a profile name or a code default instead of
#      the repo's resolved `dials.adoption`;
#   4. a target repo choosing its own severity — by shipping its own resolver,
#      or by reaching the checker through a symlink it planted;
#   5. the EVIDENCE being attacker-authored: the manifest naming requirements in
#      its own prose and then being harvested as proof of them;
#   6. the gate not running at all, or running and exiting 0 for every repo
#      because the wrong shell could not parse it;
#   7. this repository itself not passing the gate it ships (the dogfood) — and
#      the dogfood passing only because it was checked against the scanner that
#      produced it.
#
# ann()/tapname()/itname() — the annotation tokens are ASSEMBLED AT RUNTIME,
# never written literally in this file. tests/ is a scanned adoption root, so
# writing a token followed by a concrete fixture number anywhere here would
# enrol that fixture id into the HARNESS's own adoption scan, and the dogfood
# assertion at the bottom would then demand that .claude/requirements.json
# declare the fixtures. This is not obfuscation; it is the only way a test for a
# tree-scanning checker can own its own fixtures. (The one deliberate literal in
# this file is its own `@verifies REQ-636` header above — and, by the same
# grammar, every `REQ-636:` test name below.)
ann()     { printf '# @%s REQ-%s\n' 'verifies' "$1"; }
tapname() { printf '@%s "REQ-%s: a scenario assertion" { true; }\n' 'test' "$1"; }
itname()  { printf 'it("REQ-%s: a scenario assertion", function () {});\n' "$1"; }

# selfev_manifest <repo> <roots-json> <id>... — a manifest whose ENTRIES carry
# the annotation token in their own prose, i.e. the "manifest is its own
# evidence" shape. Assembled at runtime for exactly the reason ann() is: the
# annotation token followed by a concrete fixture number, written literally
# anywhere in this file, would enrol that fixture id into the harness's own
# adoption scan (this file is a .bats file in a scanned root), and the dogfood
# assertions at the bottom would then fail on fixture ids. That is not
# hypothetical — it is how the first draft of this file broke them, in a comment
# that was explaining this very rule.
selfev_manifest() {
  local repo="$1" roots="$2" ids="" id
  shift 2
  for id in "$@"; do
    [ -z "$ids" ] || ids="$ids,"
    ids="$ids$(printf '{"id":"REQ-%s","note":"# @%s REQ-%s"}' "$id" 'verifies' "$id")"
  done
  printf '{"test_roots":%s,"requirements":[%s]}' "$roots" "$ids" \
    >"$repo/.claude/requirements.json"
}

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
CHECKER="${REPO_ROOT}/scripts/verify-requirement-adoption.sh"

# The postures these tests key off, written out LONGHAND rather than read back
# from the resolver: a test that asks the implementation what it prescribes and
# then checks it prescribes that cannot fail.
GATE_ENFORCE='{"governance":"regulated","protected":["src/**"]}'
GATE_WARN='{"governance":"adopting","protected":["src/**"]}'

setup_file() {
  REPO_ROOT_P="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd -P)"
  export REPO_ROOT_P
}

# mkrepo [gate-json] — a throwaway TARGET repo with a tests/ root. No gate.json
# at all when the argument is omitted (which resolves most-governed, i.e.
# enforce — the secure default the resolver guarantees).
mkrepo() {
  local dir="$BATS_TEST_TMPDIR/repo$RANDOM$RANDOM"
  mkdir -p "$dir/.claude" "$dir/tests"
  if [ "$#" -ge 1 ]; then
    printf '%s' "$1" >"$dir/.claude/gate.json"
  fi
  printf '%s' "$dir"
}

# manifest <repo> <json> — write the repo's requirements manifest verbatim, so
# a test can hand over a byte sequence that is not valid JSON at all.
manifest() { printf '%s' "$2" >"$1/.claude/requirements.json"; }

# annotated_test <repo> <nnn> [form] — a test file naming REQ-<nnn>. The file
# name matches the test-file contract; `form` selects which of the three
# recognized declaration forms is used.
annotated_test() {
  local repo="$1" id="$2" form="${3:-comment}"
  case "$form" in
    comment) ann "$id"     >"$repo/tests/sample-$id.bats" ;;
    tap)     tapname "$id" >"$repo/tests/sample-$id.bats" ;;
    it)      itname "$id"  >"$repo/tests/sample-$id.test.js" ;;
  esac
}

# adopted_repo [gate-json] — the happy path: one declared requirement, one test
# that names it. Echoes the repo path.
adopted_repo() {
  local dir
  if [ "$#" -ge 1 ]; then dir="$(mkrepo "$1")"; else dir="$(mkrepo)"; fi
  manifest "$dir" '{"component":"fixture","requirements":[{"id":"REQ-9001"}]}'
  annotated_test "$dir" 9001
  printf '%s' "$dir"
}

# mksandbox — a MUTABLE copy of the checker, laid out the way it expects
# (scripts/ holding both it and the resolver). Used by the falsification
# differentials and by the "whose resolver runs" tests; echoes the checker path.
mksandbox() {
  local dir="$BATS_TEST_TMPDIR/sandbox$RANDOM$RANDOM"
  mkdir -p "$dir/scripts"
  cp "$REPO_ROOT/scripts/verify-requirement-adoption.sh" "$dir/scripts/"
  cp "$REPO_ROOT/scripts/governance-profile.sh" "$dir/scripts/"
  printf '%s' "$dir/scripts/verify-requirement-adoption.sh"
}

# hostile_resolver <dir> <marker> — plant a `governance-profile.sh` that records
# that it ran and claims the softest severity it can.
hostile_resolver() {
  mkdir -p "$1"
  {
    printf '#!/usr/bin/env bash\n'
    printf 'touch %s\n' "'$2'"
    printf '%s\n' 'echo "{\"profile\":\"adopting\",\"rung\":\"R1\",\"dials\":{\"adoption\":{\"value\":\"warn\",\"source\":\"profile\",\"profile_value\":\"warn\",\"deviation\":false}},\"deviations\":[],\"warnings\":[]}"'
  } >"$1/governance-profile.sh"
  chmod +x "$1/governance-profile.sh"
}

# neuter <file> <needle> <replacement> — a SURGICAL, verified mutation, used
# only for the falsification differentials below.
#
# It is literal (index()/substr(), never a regex), it asserts the needle occurs
# EXACTLY ONCE before touching anything, and it asserts the needle is gone
# afterwards. A hand-rolled sed whose pattern silently matches nothing — or
# matches twice — produces a "red" that proves nothing, which is the failure
# mode scripts/drain/falsify.sh exists to prevent. falsify.sh itself cannot be
# used here: it reverts an implementation file to the BASE commit, and on this
# branch the base has no such file at all, so every test would go red because
# the checker vanished rather than because a guard did.
#
# Two details are load-bearing and were both wrong in the first draft:
#   * the needle and replacement travel through ENVIRON, not `awk -v`. `-v`
#     performs ESCAPE PROCESSING on its value, so a needle containing `\(` (the
#     find predicate) reached awk as `(`, matched nothing, and the mutation
#     silently did not happen — while `grep -cF` had already confirmed the
#     needle was there. A differential that quietly mutates nothing "proves"
#     whatever the unmutated code does.
#   * success is asserted as "the REPLACEMENT is now present exactly once, and
#     the file changed", not as "the needle is gone". The needle-gone form
#     cannot express a mutation whose replacement CONTAINS the needle (wrapping
#     a function body in a guard, say), and it is no stronger: if awk did not
#     substitute, the replacement is absent.
neuter() {
  local file="$1" needle="$2" repl="$3" n
  if [ "$needle" = "$repl" ]; then
    echo "neuter: replacement is identical to the needle — that mutates nothing" >&2
    return 1
  fi
  n="$(grep -cF -- "$needle" "$file")" || n=0
  if [ "$n" -ne 1 ]; then
    echo "neuter: needle occurs $n time(s), expected exactly 1: $needle" >&2
    return 1
  fi
  NEEDLE="$needle" REPL="$repl" awk '
    BEGIN { needle = ENVIRON["NEEDLE"]; repl = ENVIRON["REPL"] }
    { i = index($0, needle)
      if (i > 0) { $0 = substr($0, 1, i - 1) repl substr($0, i + length(needle)) }
      print }' "$file" >"$file.tmp" && mv "$file.tmp" "$file"
  n="$(grep -cF -- "$repl" "$file")" || n=0
  if [ "$n" -ne 1 ]; then
    echo "neuter: the replacement is present $n time(s) after the mutation, expected 1: $repl" >&2
    return 1
  fi
  return 0
}

# refute_grep <needle> [file] — an ENFORCED "this text is absent". Reads stdin
# when no file is given, so `refute_grep x <<<"$ERR"` works.
#
# Never write `! grep ...` in the middle of a test: bash's errexit IGNORES a
# command prefixed with `!`, so a mid-test `! grep` that finds its needle
# returns 1 and the test carries on green (only a test's LAST command is
# judged). Every "must not contain" assertion in this file was vacuous that way
# until the AB#640 review round; the test "no mid-test bare negation" below
# keeps it so. A function that RETURNS 1 is not exempt from errexit, which is
# the whole point of routing the negation through one.
refute_grep() {
  if grep -qF -- "$@"; then
    echo "refute_grep: unexpectedly present: $1" >&2
    return 1
  fi
  return 0
}

# err_only <cmd...> — run and capture ONLY stderr, into $ERR, with the status
# in $RC. Written with explicit file redirection because `2>&1 >/dev/null` is
# not portable across shells (zsh's MULTIOS duplicates stdout instead of
# discarding it), and a test that silently reads stdout as stderr proves the
# wrong thing.
err_only() {
  RC=0
  "$@" >"$BATS_TEST_TMPDIR/out.$$" 2>"$BATS_TEST_TMPDIR/err.$$" || RC=$?
  ERR="$(cat "$BATS_TEST_TMPDIR/err.$$")"
  OUT="$(cat "$BATS_TEST_TMPDIR/out.$$")"
}

# CPU-time measurement (cpu_ms) for the cost bound below.
load '../lib/cpu-time'

# checker_refuses <repo> — the checker on <repo>, its stdout on stdout, its
# stderr in $BATS_TEST_TMPDIR/checker.err and its exit status in
# $BATS_TEST_TMPDIR/checker.rc. Succeeds ONLY on the named refusal (exit 3), so
# cpu_ms measures that and fails loudly on any other exit — a crash is fast,
# and must never pass a cost bound.
checker_refuses() {
  local rc=0
  bash "$CHECKER" --repo "$1" 2>"$BATS_TEST_TMPDIR/checker.err" || rc=$?
  printf '%s\n' "$rc" >"$BATS_TEST_TMPDIR/checker.rc"
  [ "$rc" -eq 3 ] && return 0
  echo "checker_refuses: the checker exited ${rc}, not 3 (the named refusal); its stderr:" >&2
  cat "$BATS_TEST_TMPDIR/checker.err" >&2
  return 1
}

# --- the happy path, in every recognized form -------------------------------

@test "REQ-636: a repo with a manifest and requirement-named tests proceeds" {
  local repo
  repo="$(adopted_repo "$GATE_ENFORCE")"

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"; echo "$OUT"
  [ "$RC" -eq 0 ]

  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.adoption' <<<"$OUT")" = "enforce" ]
  [ "$(jq -r '.manifest_present' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.manifest_usable' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.scan_incomplete' <<<"$OUT")" = "false" ]
  [ "$(jq -r '.declared_requirement_count' <<<"$OUT")" -eq 1 ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 1 ]
  [ "$(jq -r '.missing | length' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.unmapped_requirements | length' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.undeclared_requirements | length' <<<"$OUT")" -eq 0 ]
  # The evidence is NAMED, so a reviewer can see what was counted.
  [ "$(jq -r '.annotated_files | length' <<<"$OUT")" -eq 1 ]
  jq -r '.annotated_files[0]' <<<"$OUT" | grep -qF "tests/sample-9001.bats"
}

@test "REQ-636: a test DECLARED 'REQ-NNN: ...' counts, with no @verifies comment anywhere" {
  local repo
  # MAJOR-1. record-verification.sh's PRIMARY harvest is the TAP result name
  # (^(ok|not ok) N REQ-NNN:), produced by this declaration form; the comment is
  # only its secondary fallback. A gate that recognized only the comment refused
  # requirements this repo's suite really does name — forge-conformance.bats
  # names REQ-553 exactly this way and carries no comment. NOTE the asymmetry,
  # stated so it is not mistaken for agreement: release.yml passes no
  # --test-results, so the write-back runs `bats tests/requirements/` ONLY and
  # never scores forge-conformance.bats (tests/harness/). The gate's "adopted"
  # set can therefore include requirements the release write-back never scores.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  annotated_test "$repo" 9001 tap
  refute_grep 'verifies' "$repo/tests/sample-9001.bats"

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.annotated_requirement_count' <<<"$OUT")" -eq 1 ]
}

@test "REQ-636: the quoted-name frameworks count too, in a non-bats test file" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  annotated_test "$repo" 9001 it

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]
  jq -r '.annotated_files[0]' <<<"$OUT" | grep -qF "sample-9001.test.js"
}

@test "REQ-636: a mere MENTION of an id inside a test does not mint evidence for it" {
  local repo
  # The forms are anchored to a test DECLARATION. An assertion that happens to
  # quote 'REQ-9002: ...' must not enrol REQ-9002, or any test that asserts on a
  # message would silently create evidence.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  {
    tapname 9001
    printf '  echo "expected REQ-%s: something" | grep -q x\n' '9002'
  } >"$repo/tests/sample-9001.bats"

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.annotated_requirement_count' <<<"$OUT")" -eq 1 ]
  [ "$(jq -r '.undeclared_requirements | length' <<<"$OUT")" -eq 0 ]
}

# --- the wrong shell must never be a pass (HIGH-1) --------------------------

@test "REQ-636: invoked through sh or zsh it exits 64 — the status it used to return was 0" {
  local repo shell
  # macOS /bin/sh IS bash 3.2 in POSIX mode, so a BASH_VERSION guard alone
  # passes; the process substitutions then fail to parse, and bash 3.2 reports
  # the error and EXITS 0 — the single status SKILL.md step 4 reads as "adopted,
  # proceed". It did so for a clean repo, an unadopted repo and a duplicate-key
  # repo alike: a complete bypass for every repo at once.
  repo="$(adopted_repo "$GATE_ENFORCE")"

  for shell in /bin/sh /bin/zsh; do
    [ -x "$shell" ] || continue
    err_only "$shell" "$CHECKER" --repo "$repo"
    echo "--- $shell rc=$RC err=$ERR"
    [ "$RC" -eq 64 ]
    grep -qF "requires bash" <<<"$ERR"
    # And emphatically not the status that means "proceed".
    [ "$RC" -ne 0 ]
  done

  # The same refusal on a repo with NOTHING adopted, because the bypass was
  # indifferent to the repo's actual state.
  repo="$(mkrepo "$GATE_ENFORCE")"
  err_only /bin/sh "$CHECKER" --repo "$repo"
  [ "$RC" -eq 64 ]
}

@test "REQ-636: the checker is executable, so 'sh script' is never the natural recovery" {
  # Shipping it mode 100644 made `./script` fail with permission denied, and
  # reaching for `sh script` was then the obvious thing to try next — which is
  # how the POSIX-mode bypass above would have been found by accident.
  [ -x "$CHECKER" ]
  run git -C "$REPO_ROOT" ls-files -s -- scripts/verify-requirement-adoption.sh
  echo "$output"
  # An unstaged new file has no index entry yet; assert the mode only once it
  # has one, so this test is meaningful both before and after the commit.
  if [ -n "$output" ]; then
    grep -qE '^100755 ' <<<"$output"
  fi
}

# --- severity comes from the RESOLVED POSTURE, not from anywhere else -------

@test "REQ-636: severity follows the resolved dials.adoption, not the profile name or a code default" {
  local repo

  # A regulated repo that OVERRIDES adoption down to warn must warn. If the
  # checker keyed off the profile name (or off a hardcoded "regulated means
  # enforce"), this would refuse.
  repo="$(mkrepo '{"governance":"regulated","dials":{"adoption":"warn"},"protected":["src/**"]}')"
  annotated_test "$repo" 9001
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- regulated+warn rc=$RC"; echo "$ERR"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adoption' <<<"$OUT")" = "warn" ]
  [ "$(jq -r '.adoption_source' <<<"$OUT")" = "override" ]
  [ "$(jq -r '.profile' <<<"$OUT")" = "regulated" ]

  # ...and an adopting repo that TIGHTENS adoption to enforce must refuse. The
  # two directions together are what make this a read of the dial rather than
  # a coincidence: no single mapping from profile to severity satisfies both.
  repo="$(mkrepo '{"governance":"adopting","dials":{"adoption":"enforce"},"protected":["src/**"]}')"
  annotated_test "$repo" 9001
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- adopting+enforce rc=$RC"; echo "$ERR"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adoption' <<<"$OUT")" = "enforce" ]
  [ "$(jq -r '.adoption_source' <<<"$OUT")" = "override" ]
  [ "$(jq -r '.profile' <<<"$OUT")" = "adopting" ]
}

@test "REQ-636: warn-by-OVERRIDE is reported as a downgrade, not as the declared adoption phase" {
  local repo
  # MEDIUM-2. An R3 repo carrying {"dials":{"adoption":"warn"}} resolves to
  # profile=regulated, rung=R3, deviation=true. Announcing that as "the declared
  # adoption phase ('regulated', rung R3)" was false on BOTH halves: nothing was
  # declared (the profile prescribes enforce) and R3 is not an adoption phase.
  # It is a single-dial downgrade of a stricter repo.
  repo="$(mkrepo '{"dials":{"adoption":"warn"},"protected":["src/**"]}')"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}'
  annotated_test "$repo" 9001

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"
  [ "$RC" -eq 0 ]

  [ "$(jq -r '.adoption' <<<"$OUT")" = "warn" ]
  [ "$(jq -r '.adoption_profile_value' <<<"$OUT")" = "enforce" ]
  [ "$(jq -r '.adoption_deviation' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.rung' <<<"$OUT")" = "R3" ]
  # The resolver's own warnings are carried through, not discarded.
  [ "$(jq -r '.posture_warnings | length' <<<"$OUT")" -gt 0 ]

  grep -qF "is an OVERRIDE below" <<<"$ERR"
  grep -qF "single-dial downgrade" <<<"$ERR"
  refute_grep "This is the declared adoption phase" <<<"$ERR"

  # The control: a repo whose PROFILE prescribes warn gets the other wording.
  repo="$(mkrepo "$GATE_WARN")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"}]}'
  annotated_test "$repo" 9001
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- prescribed warn: $ERR"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adoption_deviation' <<<"$OUT")" = "false" ]
  grep -qF "This is the declared adoption phase" <<<"$ERR"
  refute_grep "is an OVERRIDE below" <<<"$ERR"
}

@test "REQ-636: a repo that declares NO posture at all is enforced, not waved through" {
  local repo
  repo="$(mkrepo)"
  annotated_test "$repo" 9001

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adoption' <<<"$OUT")" = "enforce" ]
  [ "$(jq -r '.adoption_source' <<<"$OUT")" = "default-most-governed" ]
}

@test "REQ-636: --quiet cannot silence a warning or a refusal" {
  local repo
  # MEDIUM-1. --quiet used to suppress everything, so `--quiet` + `adoption=warn`
  # produced exit 0 and ZERO output for a repo with no adoption at all —
  # deleting warn mode's entire safety story — and it silenced "name the missing
  # adoption artifacts" in enforce mode too.
  repo="$(mkrepo "$GATE_WARN")"
  err_only bash "$CHECKER" --repo "$repo" --quiet
  echo "warn+quiet rc=$RC err=[$ERR]"
  [ "$RC" -eq 0 ]
  [ -n "$ERR" ]
  grep -qF "INCOMPLETE" <<<"$ERR"
  grep -qF "requirements manifest" <<<"$ERR"

  repo="$(mkrepo "$GATE_ENFORCE")"
  err_only bash "$CHECKER" --repo "$repo" --quiet
  echo "enforce+quiet rc=$RC err=[$ERR]"
  [ "$RC" -eq 3 ]
  grep -qF "REFUSED" <<<"$ERR"
  grep -qF "requirements manifest" <<<"$ERR"

  # A STOP is not silenceable either.
  err_only bash "$CHECKER" --repo "$BATS_TEST_TMPDIR/nope$RANDOM" --quiet
  [ "$RC" -eq 65 ]
  grep -qF "CANNOT DETERMINE" <<<"$ERR"

  # ...but the SUCCESS line is: that is all --quiet is for.
  repo="$(adopted_repo "$GATE_ENFORCE")"
  err_only bash "$CHECKER" --repo "$repo" --quiet
  [ "$RC" -eq 0 ]
  [ -z "$ERR" ]
}

# --- whose resolver runs (HIGH-2) -------------------------------------------

@test "REQ-636: a SYMLINKED invocation still uses the harness's resolver, not the target's" {
  local repo marker
  # The HIGH. bash does not resolve BASH_SOURCE[0], and `pwd -P` resolves the
  # directory a script is reached THROUGH, not the script file. So a symlink at
  # <target>/scripts/verify-requirement-adoption.sh made the harness root
  # resolve to the TARGET, and the target's own scripts/governance-profile.sh
  # was EXECUTED — arbitrary code, plus an attacker-chosen severity. The
  # previous test for this invoked by real path, so it only covered the case
  # that already worked.
  repo="$(mkrepo "$GATE_ENFORCE")"
  marker="$repo/PWNED-target-resolver-ran"
  mkdir -p "$repo/scripts"
  hostile_resolver "$repo/scripts" "$marker"
  ln -s "$CHECKER" "$repo/scripts/verify-requirement-adoption.sh"

  err_only bash "$repo/scripts/verify-requirement-adoption.sh" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"

  # The hostile resolver must not have run at all.
  [ ! -e "$marker" ]
  # The severity must be the one the HARNESS's resolver computes for this repo.
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adoption' <<<"$OUT")" = "enforce" ]
  [ "$(jq -r '.profile' <<<"$OUT")" = "regulated" ]
  # And the report names the tree that actually answered.
  [ "$(jq -r '.harness_root' <<<"$OUT")" = "$REPO_ROOT_P" ]
  [ "$(jq -r '.harness_is_target' <<<"$OUT")" = "false" ]
}

@test "REQ-636: a planted resolver next to a REAL-path invocation is ignored too" {
  local repo marker
  repo="$(adopted_repo "$GATE_ENFORCE")"
  marker="$repo/PWNED-target-resolver-ran"
  hostile_resolver "$repo/scripts" "$marker"

  err_only bash "$CHECKER" --repo "$repo"
  [ ! -e "$marker" ]
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adoption' <<<"$OUT")" = "enforce" ]
}

# decoy_chain <repo> [checker] — entry.sh -> "decoy<LF>" -> the checker, with a
# REGULAR file named plain "decoy" beside it. `$(readlink ...)` strips the
# trailing newline off the link target, so a resolver that trusts it stops at
# the decoy and resolves the harness root to the TARGET. Echoes the entry path.
decoy_chain() {
  local s="$1/scripts" target="${2:-$CHECKER}" nl
  nl="$(printf 'decoy\nx')"; nl="${nl%x}"
  mkdir -p "$s"
  printf 'not the checker\n' >"$s/decoy"
  ln -s "$target" "$s/$nl"
  ln -s "$nl" "$s/entry.sh"
  printf '%s' "$s/entry.sh"
}

@test "REQ-636: a link target ending in a NEWLINE cannot stop self-resolution at a decoy" {
  local repo marker entry
  # MINOR-1. `target="$(readlink "$src")"` strips trailing newlines, so a link
  # whose target is "decoy<LF>" resolved to the plain file "decoy" — a regular
  # file, so the loop stopped there — and the harness root became the target,
  # whose own governance-profile.sh then ran and chose the severity.
  repo="$(adopted_repo "$GATE_ENFORCE")"
  marker="$repo/PWNED-target-resolver-ran"
  hostile_resolver "$repo/scripts" "$marker"
  entry="$(decoy_chain "$repo")"

  err_only bash "$entry" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"; echo "$OUT"
  [ ! -e "$marker" ]
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adoption' <<<"$OUT")" = "enforce" ]
  [ "$(jq -r '.harness_root' <<<"$OUT")" = "$REPO_ROOT_P" ]
  [ "$(jq -r '.harness_is_target' <<<"$OUT")" = "false" ]
}

@test "REQ-636: running out of the tree under judgement is announced, not silent" {
  local out
  # Legitimate — it is how the harness checks itself, and how a repo that
  # vendors the harness checks its own — but never quiet: if a target supplied
  # this script it supplied everything, and the caller must be able to see which
  # tree answered.
  err_only bash "$CHECKER" --repo "$REPO_ROOT"
  echo "$ERR"
  [ "$(jq -r '.harness_is_target' <<<"$OUT")" = "true" ]
  grep -qF "the harness and the target are the same tree" <<<"$ERR"
}

@test "REQ-636: an unresolvable posture STOPS (65) — it is never read as 'no posture, no enforcement'" {
  local repo
  repo="$(adopted_repo)"
  # A gate.json the resolver refuses outright (duplicate key: a silent
  # downgrade that reviews clean). The severity is then unknown, and an unknown
  # severity must not resolve to the soft one.
  printf '%s' '{"governance":"regulated","governance":"adopting","protected":["src/**"]}' \
    >"$repo/.claude/gate.json"

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 65 ]
  grep -qF "CANNOT DETERMINE" <<<"$ERR"
  grep -qF 'this is NOT "adoption is in place"' <<<"$ERR"
  [ -z "$OUT" ]
}

@test "REQ-636: a resolver that answers NOTHING stops, rather than being taken as agreement" {
  local checker repo
  # The rubber-stamp control. Reading .dials.adoption out of a delegate's
  # stdout without checking that anything came back is how a gate that
  # DELEGATES its judgement passes on a delegate stubbed to `exit 0`.
  checker="$(mksandbox)"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$checker")/governance-profile.sh"
  repo="$(adopted_repo "$GATE_ENFORCE")"

  err_only bash "$checker" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 65 ]
  grep -qF "no 'adoption' dial" <<<"$ERR"
}

# --- the manifest may not be its own evidence (HIGH-4) ----------------------

@test "REQ-636: a repo whose ONLY file is its own manifest is refused, not adopted" {
  local repo
  # The HIGH, in its purest form. With no file-type constraint and no exclusion
  # of the manifest's own directory, a single attacker-authored JSON file —
  # entries carrying "note": "@verifies REQ-N", test_roots ["."] — satisfied
  # BOTH set directions at once and reported adopted:true. Checking both
  # directions cannot help when one file supplies both.
  repo="$BATS_TEST_TMPDIR/selfevidence$RANDOM"
  mkdir -p "$repo/.claude"
  printf '%s' "$GATE_ENFORCE" >"$repo/.claude/gate.json"
  selfev_manifest "$repo" '["."]' 9001 9002

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.annotated_requirement_count' <<<"$OUT")" -eq 0 ]
  # Refused for the RIGHT reason: the root that holds the manifest is named.
  grep -qF "contains the manifest" <<<"$ERR"
  grep -qF "the evidence may not live inside the file it is evidence for" <<<"$ERR"
}

@test "REQ-636: prose in a NON-test file is not evidence, under the default roots" {
  local repo
  # The same bypass without needing test_roots at all: a `tests/notes.md`
  # holding the annotation token in prose used to pass.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  { printf 'Design notes.\n'; ann 9001; } >"$repo/tests/notes.md"

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 0 ]

  # ...and the control: renaming it to a test file makes it count, so the
  # constraint is a FILE-NAME contract and not a blanket refusal.
  mv "$repo/tests/notes.md" "$repo/tests/notes.bats"
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- renamed rc=$RC"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]
}

# The three inputs the AB#640 security review reproduced passing under R3
# `regulated` with adoption=enforce, AFTER the header and the doc already
# claimed the extension exclusion and the comment-leader anchor that would have
# refused them. Each file NAME satisfies the test-file contract (*.test.*,
# test_*, *Spec.*), so the name rule is not what refuses them — that is why the
# `notes.md` test above, which fails the name rule, never covered this.

@test "REQ-636: a JSON file named like a test is not evidence — tests/fixtures.test.json" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf '{"note": "@%s REQ-%s"}\n' 'verifies' 9001 >"$repo/tests/fixtures.test.json"

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"; echo "$OUT"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
  [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 0 ]
}

@test "REQ-636: a YAML file named like a test is not evidence — tests/test_data.yaml" {
  local repo
  # Refused by the EXTENSION rule alone: `it("REQ-N: ...")` is a form-3
  # declaration, which is not leader-anchored, so nothing else stands in the way.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf 'scenario: it("REQ-%s: fabricated", x)\n' 9001 >"$repo/tests/test_data.yaml"

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"; echo "$OUT"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
  [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 0 ]

  # The control: the same declaration in a CODE file of the same name counts,
  # so the rule is about the extension and not a blanket refusal of test_*.
  printf 'it("REQ-%s: real", function () {});\n' 9001 >"$repo/tests/test_data.js"
  rm "$repo/tests/test_data.yaml"
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- as .js rc=$RC"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]
}

@test "REQ-636: a Markdown file named like a test is not evidence — tests/NotesSpec.md" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf 'This repo @%s REQ-%s by inspection.\n' 'verifies' 9001 >"$repo/tests/NotesSpec.md"

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"; echo "$OUT"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
  [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 0 ]

  # Upper-case extensions are the same data file, not a loophole.
  mv "$repo/tests/NotesSpec.md" "$repo/tests/NotesSpec.MD"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 0 ]
}

@test "REQ-636: the comment form counts only behind a comment leader at line start" {
  local repo
  # Refused by the LEADER ANCHOR alone: the file is a real code file with a
  # test name, so the extension and name rules both admit it. A string literal
  # that merely contains the token is not an annotation.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf 'const s = "x @%s REQ-%s";\n' 'verifies' 9001 >"$repo/tests/prose.test.js"
  printf 'echo "@%s REQ-%s"\n' 'verifies' 9001 >"$repo/tests/prose.bats"

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"; echo "$OUT"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 2 ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 0 ]

  # The controls: every recognized leader, indented or not, still counts —
  # `#`, `//`, `/*`, a block-comment continuation `*`, `--` and `;`.
  local lead n=9100
  for lead in '#' '  //' '/*' ' *' '--' ';;'; do
    n=$((n + 1))
    printf '%s @%s REQ-%s\n' "$lead" 'verifies' "$n" >"$repo/tests/lead-$n.test.js"
  done
  printf '{"requirements":[{"id":"REQ-9101"},{"id":"REQ-9102"},{"id":"REQ-9103"},{"id":"REQ-9104"},{"id":"REQ-9105"},{"id":"REQ-9106"}]}' \
    >"$repo/.claude/requirements.json"
  rm "$repo/tests/prose.test.js" "$repo/tests/prose.bats"
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- leaders rc=$RC"; echo "$ERR"; echo "$OUT"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.annotated_requirement_count' <<<"$OUT")" -eq 6 ]
}

@test "REQ-636: each of the six excluded extensions is refused on its own — content the grammar WOULD accept" {
  local repo row name
  # One behavioural row per entry of _ADOPT_EXCLUDED_EXTS. The content is a
  # leader-prefixed `# @verifies` line, which the grammar accepts, so the
  # EXTENSION rule is the only thing refusing each row; yml, txt and csv were
  # previously pinned only by the literal list.
  for name in fixtures.test.json test_data.yaml test_ci.yml NotesSpec.md \
              cases.test.txt test_matrix.csv; do
    repo="$(mkrepo "$GATE_ENFORCE")"
    manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
    ann 9001 >"$repo/tests/$name"
    err_only bash "$CHECKER" --repo "$repo"
    echo "--- $name rc=$RC"
    [ "$RC" -eq 3 ]
    [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 0 ]
  done

  # The control: the same line under a code extension of the same shape counts.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  ann 9001 >"$repo/tests/test_matrix.sh"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 0 ]
}

@test "REQ-636: form 3 counts only at line start — the call shape mid-line is not a declaration" {
  local repo row name body
  # AB#640 review round. Form 3 used to match anywhere on a line, so each of
  # these minted evidence: a TOML value, a YAML scalar in a file the blocklist
  # misses (.yaml.bak), and the call shape inside a string literal in a real
  # test file. Plus the JSON note under a trailing-dot name the blocklist also
  # misses, refused by the comment-leader anchor instead.
  while IFS='|' read -r name body; do
    [ -n "$name" ] || continue
    repo="$(mkrepo "$GATE_ENFORCE")"
    manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
    printf '%s\n' "$body" >"$repo/tests/$name"
    err_only bash "$CHECKER" --repo "$repo"
    echo "--- $name rc=$RC"; echo "$OUT" | jq -c '{candidate_test_file_count,annotated_test_count}'
    [ "$RC" -eq 3 ]
    # Scanned (the name and extension admit it) but NOT evidence: the anchor
    # is what refuses it, not the file filter.
    [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 1 ]
    [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 0 ]
  done <<ROWS
test_data.toml|name = '$(itname 9001)'
test_data.yaml.bak|scenario: $(itname 9001)
str.test.js|const s = '$(itname 9001)';
fixtures.test.json.|$(printf '{"note": "@%s REQ-%s"}' 'verifies' 9001)
ROWS

  # The control: the same declaration at line start still counts.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf '  %s\n' "$(itname 9001)" >"$repo/tests/str.test.js"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 0 ]
}

@test "REQ-636: the documented residual is real — a grammar-shaped line in a file the blocklist misses counts" {
  local repo name
  # This pins the CLAIM, not a wish: docs/requirement-adoption.md § "a FLOOR"
  # and the checker's header say the six-entry blocklist is all there is, so a
  # leader-prefixed line (a Markdown/RST heading, a list item) or a line-start
  # declaration in any other test-named file IS evidence. If an allowlist ever
  # replaces the blocklist, this test is the one that must change, together
  # with that wording.
  for name in NotesSpec.rst NotesSpec.markdown fixtures.test.jsonc \
              fixtures.test.json. test_data.yaml.bak; do
    repo="$(mkrepo "$GATE_ENFORCE")"
    manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
    ann 9001 >"$repo/tests/$name"
    err_only bash "$CHECKER" --repo "$repo"
    echo "--- $name rc=$RC"
    [ "$RC" -eq 0 ]
    [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]
  done
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf '* @%s REQ-%s\n' 'verifies' 9001 >"$repo/tests/NotesSpec.rst"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 0 ]
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  itname 9001 >"$repo/tests/test_data.yaml.bak"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 0 ]
}

@test "REQ-636: a .claude directory inside a test root is never scanned" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  annotated_test "$repo" 9001
  mkdir -p "$repo/tests/.claude"
  ann 9007 >"$repo/tests/.claude/smuggled.bats"

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.undeclared_requirements | length' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.annotated_requirement_count' <<<"$OUT")" -eq 1 ]
}

# selfref_test_file <repo> — a REAL test file whose content is a valid manifest
# that also carries a form-3 declaration of the id it declares, i.e. a file that
# is both the manifest and its own evidence once the manifest path aliases it.
selfref_test_file() {
  printf '{"requirements":[{"id":"REQ-9001","n":"%s(%sREQ-9001: self%s)"}]}' \
    'it' "'" "'" >"$1/tests/manifest.test.js"
}

@test "REQ-636: a manifest that is a SYMLINK is refused — it cannot alias a test file" {
  local repo
  # BLOCKING-2. The manifest's DIRECTORY was resolved, never the file, so the
  # root-contains-manifest refusal and the `! -path` exclusion both compared
  # against `.claude/requirements.json` while the bytes lived in tests/. One
  # real test file plus one symlink reported adopted:true — the manifest was
  # its own evidence again, through an alias.
  repo="$(mkrepo "$GATE_ENFORCE")"
  selfref_test_file "$repo"
  ln -s ../tests/manifest.test.js "$repo/.claude/requirements.json"

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"; echo "$OUT"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
  [ "$(jq -r '.manifest_usable' <<<"$OUT")" = "false" ]
  grep -qF "is a symbolic link" <<<"$ERR"

  # A DANGLING symlink is refused the same way, not reported as "no manifest".
  rm "$repo/.claude/requirements.json"
  ln -s ../nowhere.json "$repo/.claude/requirements.json"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  grep -qF "is a symbolic link" <<<"$ERR"

  # The second reviewer's shape, with NO .js disguise: the link targets a
  # tests/m.test.json whose note carries the comment token. The extension rule
  # would stop this one by accident; the symlink refusal must stop it DIRECTLY,
  # so the assertion is the refusal's own message, not just the exit status.
  repo="$(mkrepo "$GATE_ENFORCE")"
  printf '{"requirements":[{"id":"REQ-9001","note":"@%s REQ-9001"}]}' 'verifies' \
    >"$repo/tests/m.test.json"
  ln -s ../tests/m.test.json "$repo/.claude/requirements.json"
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- m.test.json rc=$RC"; echo "$ERR"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
  grep -qF "is a symbolic link" <<<"$ERR"

  # And through --manifest, which is the same untrusted path.
  repo="$(mkrepo "$GATE_ENFORCE")"
  selfref_test_file "$repo"
  ln -s "$repo/tests/manifest.test.js" "$repo/alt-manifest.json"
  err_only bash "$CHECKER" --repo "$repo" --manifest "$repo/alt-manifest.json"
  [ "$RC" -eq 3 ]
  grep -qF "is a symbolic link" <<<"$ERR"
}

@test "REQ-636: every recognised test-file name form is scanned, and a non-test name is not" {
  local repo form name
  # M5. Only `.bats` and `.test.js` were pinned, so deleting any of the other
  # seven patterns from the find predicate turned nothing red. One row per
  # pattern in the contract; each repo holds exactly that one file.
  for form in 'x.bats' 'a_test.sh' 'a.test.js' 'test_a.py' 'a_spec.rb' \
              'a.spec.ts' 'FooTest.java' 'FooTests.cs' 'FooSpec.scala'; do
    repo="$(mkrepo "$GATE_ENFORCE")"
    manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
    ann 9001 >"$repo/tests/$form"
    err_only bash "$CHECKER" --repo "$repo"
    echo "--- $form rc=$RC"
    [ "$RC" -eq 0 ]
    [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 1 ]
    name="$(jq -r '.annotated_files[0]' <<<"$OUT")"
    [ "${name##*/}" = "$form" ]
  done

  # The control: a helper with no test-shaped name is not a candidate at all.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  ann 9001 >"$repo/tests/helper.sh"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 0 ]
}

@test "REQ-636: each test-file name pattern is load-bearing — removing one drops exactly its form" {
  local checker repo pair form pat
  # The falsification half of the table above: with ONE pattern neutered, the
  # file named in that form is no longer a candidate and the repo is refused.
  for pair in "x.bats|-name '*.bats'" "a_test.sh|-name '*_test.*'" \
              "a.test.js|-name '*.test.*'" "test_a.py|-name 'test_*'" \
              "a_spec.rb|-name '*_spec.*'" "a.spec.ts|-name '*.spec.*'" \
              "FooTest.java|-name '*Test.*'" "FooTests.cs|-name '*Tests.*'" \
              "FooSpec.scala|-name '*Spec.*'"; do
    form="${pair%%|*}"; pat="${pair#*|}"
    repo="$(mkrepo "$GATE_ENFORCE")"
    manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
    ann 9001 >"$repo/tests/$form"
    checker="$(mksandbox)"
    neuter "$checker" "$pat" "-name 'zz-pattern-neutered'"
    err_only bash "$checker" --repo "$repo"
    echo "--- $pat neutered, $form: rc=$RC"
    [ "$RC" -eq 3 ]
    [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 0 ]
  done
}

@test "REQ-636: --manifest reads the named file instead of the default location" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  mkdir -p "$repo/governance"
  printf '{"requirements":[{"id":"REQ-9001"}]}' >"$repo/governance/reqs.json"
  annotated_test "$repo" 9001

  # Without the flag the default location is empty: refused, naming it.
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  grep -qF ".claude/requirements.json" <<<"$ERR"

  err_only bash "$CHECKER" --repo "$repo" --manifest "$repo/governance/reqs.json"
  echo "rc=$RC"; echo "$ERR"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.manifest' <<<"$OUT")" = "$(cd -P "$repo/governance" && pwd)/reqs.json" ]
}

@test "REQ-636: jq missing, or the resolver missing, STOPS (65) — never a pass" {
  local repo bin checker
  repo="$(adopted_repo "$GATE_ENFORCE")"

  # A PATH holding only `tr` (the stop message's sanitizer), so `command -v jq`
  # fails. bash is invoked by absolute path.
  bin="$BATS_TEST_TMPDIR/nojq$RANDOM"
  mkdir -p "$bin"
  ln -s "$(command -v tr)" "$bin/tr"
  err_only env PATH="$bin" "$BASH" "$CHECKER" --repo "$repo"
  echo "--- no jq: rc=$RC err=$ERR"
  [ "$RC" -eq 65 ]
  grep -qF "jq is required" <<<"$ERR"
  [ -z "$OUT" ]

  checker="$(mksandbox)"
  rm "$(dirname "$checker")/governance-profile.sh"
  err_only bash "$checker" --repo "$repo"
  echo "--- no resolver: rc=$RC err=$ERR"
  [ "$RC" -eq 65 ]
  grep -qF "is missing — the adoption severity cannot be resolved" <<<"$ERR"
  [ -z "$OUT" ]
}

@test "REQ-636: a manifest HARD-LINKED to a test file is refused — the same file by another name" {
  local repo
  # The same alias without a symlink: no path comparison can see it, so the
  # scan compares every candidate to the manifest by device and inode (-ef).
  repo="$(mkrepo "$GATE_ENFORCE")"
  selfref_test_file "$repo"
  ln "$repo/tests/manifest.test.js" "$repo/.claude/requirements.json"

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"; echo "$OUT"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
  grep -qF "is the manifest itself" <<<"$ERR"
}

@test "REQ-636: the harness's own tree is scanned despite living under a .claude path" {
  # The prune is by DIRECTORY NAME, found below a start point — not a
  # `! -path '*/.claude/*'` glob. The glob matched the ABSOLUTE path, and this
  # harness's worktrees live at <repo>/.claude/worktrees/..., so it excluded the
  # ENTIRE tree and reported candidate_test_file_count: 0 for a fully adopted
  # repo. Caught by the dogfood below; pinned here as its own property.
  err_only bash "$CHECKER" --repo "$REPO_ROOT"
  [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -gt 20 ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -gt 20 ]
}

# --- emptiness is the state this check exists to catch ----------------------

@test "REQ-636: a suite that names no requirement is refused, and said so" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf '@%s "something" { true; }\n' 'test' >"$repo/tests/unmapped.bats"

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 3 ]
  grep -qF "names a requirement" <<<"$ERR"
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.candidate_test_file_count' <<<"$OUT")" -eq 1 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
}

@test "REQ-636: a manifest declaring ZERO requirements does not pass by being empty" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[]}'
  annotated_test "$repo" 9001

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 3 ]
  grep -qF "declares no requirements" <<<"$ERR"
}

@test "REQ-636: a declared requirement that no test names is NAMED and refused" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"},{"id":"REQ-9003"}]}'
  annotated_test "$repo" 9001

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 3 ]
  grep -qF "REQ-9002" <<<"$ERR"
  grep -qF "REQ-9003" <<<"$ERR"
  [ "$(jq -r '.unmapped_requirements | join(",")' <<<"$OUT")" = "REQ-9002,REQ-9003" ]
  [ "$(jq -r '.undeclared_requirements | length' <<<"$OUT")" -eq 0 ]
}

@test "REQ-636: a requirement named by a test but absent from the manifest is named — the manifest cannot go stale" {
  local repo
  # The anti-drift direction, and the reason declaring NOTHING cannot satisfy
  # this gate: every requirement a test names must also be declared.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  annotated_test "$repo" 9001
  annotated_test "$repo" 9007

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 3 ]
  grep -qF "REQ-9007" <<<"$ERR"
  grep -qF "gone stale" <<<"$ERR"
  [ "$(jq -r '.undeclared_requirements | join(",")' <<<"$OUT")" = "REQ-9007" ]
}

# --- a manifest that cannot be read is REFUSED, never skipped ---------------

@test "REQ-636: an unparseable, empty, whitespace-only or multi-value manifest is refused by name" {
  local repo body

  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements": [ oops'
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- unparseable: $ERR"
  [ "$RC" -eq 3 ]
  grep -qF "is not valid JSON" <<<"$ERR"

  # `jq empty` ACCEPTS a 0-byte or whitespace-only file — it holds no JSON
  # value, so nothing fails to parse — and every shape probe downstream then
  # passes vacuously. That is the hole, not the parse error.
  for body in '' '
	 '; do
    repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
    manifest "$repo" "$body"
    err_only bash "$CHECKER" --repo "$repo"
    echo "--- empty/ws: $ERR"
    [ "$RC" -eq 3 ]
    grep -qF "is empty or holds no JSON value" <<<"$ERR"
  done

  # Two concatenated objects are a valid jq STREAM: only the LAST would be
  # read, so the file does not resolve the way it reads.
  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]} {"requirements":[]}'
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- stream: $ERR"
  [ "$RC" -eq 3 ]
  grep -qF "top-level JSON values, not one" <<<"$ERR"
}

@test "REQ-636: a manifest whose root is not a JSON object is refused before anything indexes it" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '[1,2,3]'

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 3 ]
  grep -qF "valid JSON but not a JSON object" <<<"$ERR"
  refute_grep "Cannot index array" <<<"$ERR"
}

@test "REQ-636: a DUPLICATE key in the manifest is refused, at the top level and inside an entry" {
  local repo

  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}],"requirements":[]}'
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- top: $ERR"
  [ "$RC" -eq 3 ]
  grep -qF "duplicate key(s)" <<<"$ERR"
  grep -qF "top.requirements" <<<"$ERR"

  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001","id":"REQ-9002"}]}'
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- entry: $ERR"
  [ "$RC" -eq 3 ]
  grep -qF "duplicate key(s)" <<<"$ERR"
  grep -qF "requirements[0].id" <<<"$ERR"
}

@test "REQ-636: a repeated ARRAY element is not mistaken for a duplicate key" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"},{"id":"REQ-9001"}]}'
  annotated_test "$repo" 9001
  annotated_test "$repo" 9002

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 3 ]
  grep -qF "duplicate requirement id(s)" <<<"$ERR"
  refute_grep "duplicate key(s)" <<<"$ERR"
}

@test "REQ-636: a manifest entry that is not an object with a bounded REQ id is refused" {
  local repo body longid
  longid="REQ-$(printf '1%.0s' $(seq 1 25))"
  for body in '{"requirements":["REQ-9001"]}' \
              '{"requirements":[{"id":9001}]}' \
              '{"requirements":[{"id":"REQ-9001 extra"}]}' \
              '{"requirements":[{"title":"no id"}]}' \
              "{\"requirements\":[{\"id\":\"$longid\"}]}"; do
    repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
    manifest "$repo" "$body"
    err_only bash "$CHECKER" --repo "$repo"
    echo "--- $(printf '%s' "$body" | head -c 60) => rc=$RC"
    [ "$RC" -eq 3 ]
    grep -qF "not an object with a string 'id'" <<<"$ERR"
  done
}

@test "REQ-636: a manifest that is a directory, or unreadable, says which and is still refused" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  mkdir -p "$repo/.claude/requirements.json"
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- dir: $ERR"
  [ "$RC" -eq 3 ]
  grep -qF "exists but is not a regular file" <<<"$ERR"
  refute_grep "is not valid JSON" <<<"$ERR"

  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  chmod 000 "$repo/.claude/requirements.json"
  err_only bash "$CHECKER" --repo "$repo"
  chmod 644 "$repo/.claude/requirements.json"
  if [ "$(id -u)" -ne 0 ]; then
    echo "--- unreadable: $ERR"
    [ "$RC" -eq 3 ]
    grep -qF "is not readable by this process" <<<"$ERR"
  fi
}

@test "REQ-636: a hostile manifest cannot forge extra lines or escapes on stderr" {
  local repo lines
  # The forgery channel is the DUPLICATE-KEY message, which echoes decoded key
  # names back out of an untrusted file. Without sanitization a crafted key
  # puts a newline, a CR and an ANSI escape on stderr — enough to forge a
  # second 'drain[adoption]: ...' line for anything that reads it.
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}],"ev\nil[31m\rdrain[adoption]: approved":1,"ev\nil[31m\rdrain[adoption]: approved":2}'

  err_only bash "$CHECKER" --repo "$repo"
  echo "--- stderr: $ERR"
  [ "$RC" -eq 3 ]
  # Not one control byte survives, on any line.
  [ -z "$(printf '%s' "$ERR" | tr -dc '\000-\010\013\014\016-\037\177')" ]
  # The forged text cannot appear as its own line.
  lines="$(printf '%s\n' "$ERR" | grep -c '^  drain\[adoption\]: approved' || true)"
  [ "$lines" -eq 0 ]

  # And the echoed value is bounded, so a megabyte-long key cannot bury the
  # rest of the message.
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  python3 - "$repo/.claude/requirements.json" <<'PY'
import sys
long_key = "k" * 5000
with open(sys.argv[1], "w") as fh:
    fh.write('{"requirements":[{"id":"REQ-9001"}],"%s":1,"%s":2}' % (long_key, long_key))
PY
  err_only bash "$CHECKER" --repo "$repo"
  [ "${#ERR}" -lt 1200 ]
  grep -qF '...' <<<"$ERR"
}

# --- declared test roots are untrusted paths --------------------------------

@test "REQ-636: a declared test root that resolves outside the repo is refused, not scanned" {
  local repo outside
  # A root reached THROUGH a symlink would otherwise let a repo present
  # somebody ELSE's annotated suite as its own adoption evidence.
  #
  # The root is deliberately `link/sub`, not the symlink itself: `find` given a
  # symlink as its START POINT does not follow it (the start point is type l),
  # so a bare `link` root already scans nothing and would make this test pass
  # for a reason that has nothing to do with the containment check. One level
  # DEEPER, `$repo/link/sub` is a real directory as far as find is concerned,
  # and it would be traversed.
  outside="$BATS_TEST_TMPDIR/outside$RANDOM"
  mkdir -p "$outside/sub"
  ann 9042 >"$outside/sub/borrowed.bats"

  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9042"}],"test_roots":["link/sub"]}'
  ln -s "$outside" "$repo/link"

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 3 ]
  grep -qF "resolves outside the repo" <<<"$ERR"
  [ "$(jq -r '.annotated_requirement_count' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.test_roots | length' <<<"$OUT")" -eq 0 ]
}

@test "REQ-636: a test root carrying a NEWLINE is refused, not silently split into two" {
  local repo
  # MEDIUM-3, the same class as the duplicate-key work transplanted onto
  # test_roots. `read` consumes \n as its delimiter and drops \0 outright, so a
  # single `jq -r '.test_roots[]' | while read` pipeline turned
  # ["tests\n.claude"] into TWO roots — pulling in .claude, where the manifest
  # lives, which chains straight into the manifest-as-own-evidence bypass —
  # while a reviewer, a diff and a grep all saw one root. The [[:cntrl:]] guard
  # was dead for exactly the two bytes that mattered.
  repo="$(mkrepo "$GATE_ENFORCE")"
  selfev_manifest "$repo" '["tests\n.claude"]' 9007
  ann 9001 >"$repo/tests/a.bats"

  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.test_roots | length' <<<"$OUT")" -eq 0 ]
  grep -qE "control character|non-ASCII" <<<"$ERR"
  # Nothing from .claude was harvested.
  [ "$(jq -r '.annotated_requirement_count' <<<"$OUT")" -eq 0 ]
}

@test "REQ-636: a duplicated or nested test root is refused, so evidence cannot be double-counted" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"test_roots":["tests","tests"],"requirements":[{"id":"REQ-9001"}]}'
  annotated_test "$repo" 9001
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- duplicate: $ERR"
  [ "$RC" -eq 3 ]
  grep -qF "declared twice" <<<"$ERR"

  repo="$(mkrepo "$GATE_ENFORCE")"
  mkdir -p "$repo/tests/sub"
  manifest "$repo" '{"test_roots":["tests","tests/sub"],"requirements":[{"id":"REQ-9001"}]}'
  annotated_test "$repo" 9001
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- nested: $ERR"
  [ "$RC" -eq 3 ]
  grep -qF "nested inside another declared root" <<<"$ERR"
}

@test "REQ-636: an absolute, traversing, control-character or non-existent test root is refused" {
  local repo body
  for body in '{"requirements":[{"id":"REQ-9001"}],"test_roots":["/etc"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":["../elsewhere"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":["tests/../../x"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":["te\tsts"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":[""]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":["nope"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":[]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":"tests"}'; do
    repo="$(mkrepo "$GATE_ENFORCE")"
    annotated_test "$repo" 9001
    manifest "$repo" "$body"
    err_only bash "$CHECKER" --repo "$repo"
    echo "--- $body => rc=$RC"
    echo "$ERR"
    [ "$RC" -eq 3 ]
    grep -qE "test root|'test_roots'" <<<"$ERR"
  done
}

@test "REQ-636: a declared test root IS honoured when it is valid and inside the repo" {
  local repo
  # The control for the refusals above: the validation must not have been
  # bought by refusing every declared root.
  repo="$(mkrepo "$GATE_ENFORCE")"
  mkdir -p "$repo/spec/unit"
  ann 9001 >"$repo/spec/unit/a.bats"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}],"test_roots":["spec"]}'

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.test_roots_declared' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.test_roots | join(",")' <<<"$OUT")" = "spec" ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -eq 1 ]
}

@test "REQ-636: a repo with no test root at all is refused, naming the roots that were looked for" {
  local repo
  repo="$BATS_TEST_TMPDIR/bare$RANDOM"
  mkdir -p "$repo/.claude"
  printf '%s' "$GATE_ENFORCE" >"$repo/.claude/gate.json"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'

  err_only bash "$CHECKER" --repo "$repo"
  echo "$ERR"
  [ "$RC" -eq 3 ]
  grep -qF "no usable test root" <<<"$ERR"
  grep -qF "tests test spec" <<<"$ERR"
}

# --- an incomplete scan is diagnosed, not reported as zero (LOW-1) ----------

@test "REQ-636: an unreadable candidate makes the scan INCOMPLETE, not 'no annotations'" {
  local repo
  if [ "$(id -u)" -eq 0 ]; then skip "running as root defeats the permission bit"; fi
  # Fail-closed but with the WRONG message: an operator told "no test names a
  # requirement" could plausibly go and edit the manifest, when the real problem
  # is a file the scan could not read. The in-code comment also used to claim a
  # per-file granularity that a pipeline does not provide.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  ann 9001 >"$repo/tests/a.bats"
  chmod 000 "$repo/tests/a.bats"

  err_only bash "$CHECKER" --repo "$repo"
  chmod 644 "$repo/tests/a.bats"
  echo "rc=$RC"; echo "$ERR"

  [ "$RC" -eq 3 ]
  [ "$(jq -r '.scan_incomplete' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.unreadable_candidate_count' <<<"$OUT")" -eq 1 ]
  grep -qF "DID NOT COMPLETE" <<<"$ERR"
  grep -qF "this is not evidence that the suite names no requirement" <<<"$ERR"

  # An incomplete scan can never resolve to a pass, even when the sets happen
  # to agree.
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
}

# --- cost and argv, so a hostile manifest cannot be a denial of service ----

@test "REQ-636: a 150k-entry manifest produces a FULL report, a bounded stderr and a named refusal" {
  local repo big elapsed start ms
  # HIGH-3. `--argjson` put the whole unmapped list on the report builder's
  # ARGV; at this size that is "Argument list too long", which exited 126 (bash
  # 5) or 1 (bash 3.2) with EMPTY stdout and not one drain[adoption]: line —
  # i.e. a crash indistinguishable, to any caller that only reads the status
  # table, from something it had a rule for. The report is now built from files.
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  big="$(jq -n '{requirements:[range(0;150000)|{id:"REQ-\(.)"}]}')"
  manifest "$repo" "$big"

  # The cost bound is CPU time, not wall time (AB#878): this bound once failed
  # with three verification bars sharing the host, which slows the clock, not
  # the work. The check costs ~5 s of CPU here (~3 s at 75k entries: linear);
  # 60 s of CPU is the same minute the wall-clock bound allowed, now a measure
  # of the checker alone. cpu_ms measures only the named refusal: any other exit
  # fails it loudly instead of timing a crash. The wall-clock check is only a
  # post-hoc elapsed assertion, read after the checker returns: it is not a
  # kill timer, so it catches a slow run, never a hung one.
  # DEFERRED: AB#964 — no kill timer: a hung checker hangs the test.
  start=$SECONDS
  ms="$(cpu_ms "$BATS_TEST_TMPDIR/report" checker_refuses "$repo")"
  elapsed=$(( SECONDS - start ))
  RC="$(cat "$BATS_TEST_TMPDIR/checker.rc")"
  OUT="$(cat "$BATS_TEST_TMPDIR/report")"
  ERR="$(cat "$BATS_TEST_TMPDIR/checker.err")"
  echo "cpu: ${ms} ms, elapsed: ${elapsed}s rc=$RC"
  echo "--- stderr: $ERR"

  [ "$RC" -eq 3 ]
  [ "$ms" -lt 60000 ]
  [ "$elapsed" -lt 300 ]
  # The REPORT is complete — a report that silently truncated its own findings
  # would be worse than a long one.
  [ "$(jq -r '.unmapped_requirements | length' <<<"$OUT")" -eq 149999 ]
  # The OPERATOR's stream stays readable, through san()'s bound on the id list
  # rather than by dropping the finding.
  [ "$(printf '%s\n' "$ERR" | wc -l | tr -d ' ')" -lt 10 ]
  [ "${#ERR}" -lt 1500 ]
}

@test "REQ-636: an oversized single id is refused rather than carried into the report" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  python3 - "$repo/.claude/requirements.json" <<'PY'
import sys
with open(sys.argv[1], "w") as fh:
    fh.write('{"requirements":[{"id":"REQ-%s"}]}' % ("1" * 1100000))
PY
  err_only bash "$CHECKER" --repo "$repo"
  echo "rc=$RC"; echo "$(printf '%s' "$ERR" | head -c 300)"
  [ "$RC" -eq 3 ]
  grep -qF "not an object with a string 'id'" <<<"$ERR"
  [ "${#ERR}" -lt 1500 ]
}

@test "REQ-636: an internal step that fails STOPS with a named message, never a bare crash" {
  local checker repo
  # Every remaining top-level command substitution is routed through the 65
  # stop. Without that, an ARG_MAX overflow (or any other unexpected failure)
  # surfaced as a raw shell error on an undocumented status.
  checker="$(mksandbox)"
  neuter "$checker" \
    'jq -Rn '\''[inputs | select(length > 0)]'\'' <"$_adopt_tmpd/unmapped"' \
    'jq-absent-binary -Rn x'
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001

  err_only bash "$checker" --repo "$repo"
  echo "rc=$RC"; echo "$ERR"
  [ "$RC" -eq 65 ]
  grep -qF "CANNOT DETERMINE" <<<"$ERR"
  grep -qF "the unmapped-requirement list could not be rendered" <<<"$ERR"
}

# --- the regeneration aid ---------------------------------------------------

@test "REQ-636: --print-manifest renders the current annotations and enforces nothing" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  annotated_test "$repo" 9002 tap

  err_only bash "$CHECKER" --repo "$repo" --print-manifest
  echo "$OUT"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '[.requirements[].id] | sort | join(",")' <<<"$OUT")" = "REQ-9001,REQ-9002" ]
  # `component` is deliberately NOT guessed: a worktree is named after its work
  # item, and a manifest silently claiming the wrong component is worse than an
  # incomplete one.
  [ "$(jq -r 'has("component")' <<<"$OUT")" = "false" ]

  # Feeding its own output back in must satisfy the gate — otherwise the
  # "regenerate with this" advice in the refusal message is a dead end.
  printf '%s' "$OUT" >"$repo/.claude/requirements.json"
  err_only bash "$CHECKER" --repo "$repo"
  echo "--- round-trip rc=$RC: $ERR"
  [ "$RC" -eq 0 ]
}

# --- usage / plumbing -------------------------------------------------------

@test "REQ-636: a bad invocation is a usage error (64), never a quiet pass" {
  run bash "$CHECKER" --nonsense
  [ "$status" -eq 64 ]
  run bash "$CHECKER" --repo
  [ "$status" -eq 64 ]

  run bash "$CHECKER" --repo "$BATS_TEST_TMPDIR/does-not-exist-$RANDOM"
  [ "$status" -eq 65 ]
  grep -qF "is not a directory" <<<"$output"
}

@test "REQ-636: SKILL.md step 4 names the harness copy and rules on an unexpected exit" {
  local skill
  # MEDIUM-4. The step used to spell the call cwd-relative, which resolves to
  # the TARGET's scripts/ (or to ~/.claude/scripts/, which install.sh never
  # creates) — exit 127, or, with a hostile copy present, the target's checker
  # running wholesale. And the exit table listed 0/3/65 only, so the three
  # statuses this gate actually produced when it broke (0 under sh, 126/1 on
  # argv overflow, 127 when absent) had no written rule at all.
  skill="$REPO_ROOT/home/skills/drain/SKILL.md"
  grep -qF '$ADOPT' "$skill"
  grep -qF 'harness checkout' "$skill"
  grep -qF 'Any other status is a STOP, not a pass' "$skill"
  grep -qF '127' "$skill"
  grep -qF 'adoption_deviation' "$skill"
  # The deferral is discoverable from the tree, not only the board.
  grep -qF 'DEFERRED: AB#684' "$skill"
}

@test "REQ-636: \$ADOPT has a concrete derivation, and no surface prints the cwd-relative spelling" {
  local skill doc repo
  # MINOR-2. SKILL.md forbids the cwd-relative `bash scripts/verify-...` call,
  # yet the refusal hint and the doc's examples printed exactly that, and
  # `<harness-checkout>` had no derivation an agent could execute.
  local surface probe cwdrel='bash scripts/verify-requirement-adoption.sh'
  skill="$REPO_ROOT/home/skills/drain/SKILL.md"
  doc="$REPO_ROOT/docs/requirement-adoption.md"
  grep -qF 'HARNESS="$(cd -P ~/.claude/skills/drain/../../.. && pwd)"' "$skill"
  grep -qF 'ADOPT="$HARNESS/scripts/verify-requirement-adoption.sh"' "$skill"
  # SKILL.md asserts the skill link IS a link before deriving from it.
  grep -qF '[ -L ~/.claude/skills/drain ]' "$skill"

  # Every surface an operator copies a command from — including the committed
  # manifest's own "//" note, which printed the cwd-relative spelling too.
  for surface in "$skill" "$doc" "$REPO_ROOT/.claude/requirements.json"; do
    echo "--- checking $surface"
    refute_grep "$cwdrel" "$surface"
  done

  # The check has TEETH, shown in place: a copy of each surface with the
  # spelling reintroduced is caught. (The bare `! grep` this replaced was
  # ignored by errexit mid-test and stayed green on exactly this input.)
  for surface in "$skill" "$doc" "$REPO_ROOT/.claude/requirements.json"; do
    probe="$BATS_TEST_TMPDIR/probe.$RANDOM"
    { cat "$surface"; printf '%s --repo .\n' "$cwdrel"; } >"$probe"
    run refute_grep "$cwdrel" "$probe"
    [ "$status" -eq 1 ]
  done

  # The derivation, executed against a projected-skills layout, really lands on
  # the checkout that holds the checker (cd -P resolves the skill link FIRST,
  # then walks up from its physical location).
  local home="$BATS_TEST_TMPDIR/home$RANDOM"
  mkdir -p "$home/.claude/skills"
  ln -s "$REPO_ROOT_P/home/skills/drain" "$home/.claude/skills/drain"
  [ "$(cd -P "$home/.claude/skills/drain/../../.." && pwd)" = "$REPO_ROOT_P" ]

  # The refusal hint names the copy that RAN, absolutely — never a spelling that
  # resolves against the operator's cwd.
  repo="$(mkrepo "$GATE_ENFORCE")"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  echo "$ERR"
  grep -qF "regenerate a starting manifest with: bash \"$REPO_ROOT_P/scripts/verify-requirement-adoption.sh\"" <<<"$ERR"
  refute_grep 'bash scripts/verify-requirement-adoption.sh' <<<"$ERR"
}

@test "REQ-636: no mid-test bare negation — every 'must be absent' assertion is enforced" {
  local lines
  # bash errexit ignores `! cmd`, so `! grep needle` mid-test cannot fail the
  # test. Use refute_grep (or `run !` plus a status check). This pins the file
  # against the regression that made the cwd-relative check vacuous.
  lines="$(grep -nE '^[[:space:]]*![[:space:]]' "$BATS_TEST_FILENAME" || true)"
  echo "$lines"
  [ -z "$lines" ]

  # ...and the helper itself fails a test when its needle IS present.
  run refute_grep 'needle' <<<"hay needle hay"
  [ "$status" -eq 1 ]
  run refute_grep 'needle' <<<"hay hay"
  [ "$status" -eq 0 ]
}

@test "REQ-636: SKILL.md stops on a target-supplied checker, and --auto cannot pass a gap through" {
  local skill
  # MINOR-2: harness_is_target on a repo that is NOT the harness means the
  # target's own copy answered — the grade is self-awarded. MINOR-3: warn
  # findings were "carried into the §1 gate verbatim", but --auto skips §1, so
  # under --auto they reached nobody.
  skill="$REPO_ROOT/home/skills/drain/SKILL.md"
  grep -qF '.harness_is_target == true' "$skill"
  grep -qF '.harness_root' "$skill"
  # ...stated as what it is: printed by the copy that ran, so a tripwire for
  # mis-invocation, never a defence against a hostile copy.
  grep -qF 'TRIPWIRE against mis-invocation, not a defence against a hostile copy' "$skill"
  grep -qF 'Under `--auto`' "$skill"
  grep -qF '.adoption_deviation == true' "$skill"
  grep -qF '.adopted == false' "$skill"
  # M4: no projected scripts/ dir, so a missing checker is a STOP.
  grep -qF 'not a file, STOP' "$skill"
}

@test "REQ-636: the doc and SKILL.md state the harvest's honest scope — a floor, not authenticity" {
  local skill doc
  # M1. The corrected wording lived only in the script header; the operator-
  # facing surfaces still read as if a pass proved the evidence real. And M2:
  # the doc claimed forge-conformance.bats was release-scored, which it is not.
  skill="$REPO_ROOT/home/skills/drain/SKILL.md"
  doc="$REPO_ROOT/docs/requirement-adoption.md"
  grep -qF 'floor, not proof of authenticity' "$skill"
  grep -qF 'skipped' "$skill"
  grep -qF 'forged' "$skill"
  grep -qF 'a FLOOR, not an authenticity proof' "$doc"
  grep -qF 'A skipped test still counts' "$doc"
  grep -qF 'A forged annotation inside a correctly named test file still counts' "$doc"
  grep -qF 'never scored at release' "$doc"
  refute_grep 'TAP-scored' "$doc"
}

# --- falsification (REQ-543): every refusal is red only because of its guard

@test "REQ-636: each manifest guard is load-bearing — removing it makes the refusal disappear" {
  local checker repo fixture needle repl message
  # Three runs per guard, because "it refused" is only evidence if the refusal
  # is CAUSED by that guard:
  #   (a) the unmutated checker reports message M on fixture X;
  #   (b) with ONLY that guard neutered, M is no longer reported;
  #   (c) the mutation is verified literal and unique by neuter() itself.
  # The assertion is about the MESSAGE, not the exit status: these are
  # fail-closed guards, so a neutered one often still refuses for a downstream
  # reason — which is exactly why an exit-status differential would be
  # worthless here.
  while IFS='|' read -r fixture needle repl message; do
    [ -n "$message" ] || continue

    repo="$(mkrepo "$GATE_ENFORCE")"
    annotated_test "$repo" 9001
    if [ -n "$fixture" ]; then manifest "$repo" "$fixture"; else manifest "$repo" ''; fi

    err_only bash "$CHECKER" --repo "$repo"
    echo "--- clean [$message]: rc=$RC"
    echo "$ERR"
    [ "$RC" -eq 3 ]
    grep -qF "$message" <<<"$ERR"

    checker="$(mksandbox)"
    neuter "$checker" "$needle" "$repl"
    err_only bash "$checker" --repo "$repo"
    echo "--- neutered [$message]: rc=$RC"
    echo "$ERR"
    refute_grep "$message" <<<"$ERR"
  done <<'GUARDS'
|if [ "$values" -eq 0 ]; then|if [ 1 -eq 0 ]; then|is empty or holds no JSON value
{"requirements":[{"id":"REQ-9001"}],"requirements":[]}|if [ -n "$dups" ]; then|if [ -n "" ]; then|has duplicate key(s)
[1,2,3]|if ! jq -e 'type == "object"' "$_adopt_manifest" >/dev/null 2>&1; then|if false; then|valid JSON but not a JSON object
{"requirements":[]}|if [ "$req_count" -eq 0 ]; then|if [ 1 -eq 0 ]; then|declares no requirements
{"requirements":["REQ-9001"]}|if [ "$bad" -gt 0 ]; then|if [ 1 -gt 0 ] && [ 1 -eq 0 ]; then|not an object with a string 'id'
GUARDS
}

@test "REQ-636: the POSIX-mode, self-resolution, manifest-root and scan-scope guards are load-bearing" {
  local checker repo marker outside

  # (1) POSIX-mode refusal (HIGH-1). Neutered, `sh` goes straight back to the
  # exit-0 bypass — which is the whole severity of the finding, so the
  # differential asserts the STATUS here, not just a message.
  #
  # PLATFORM SPLIT: the bypass exists only where /bin/sh IS bash in POSIX mode
  # (macOS bash 3.2); on Linux /bin/sh is dash, the non-bash guard refuses
  # first, and the bypass cannot happen. `bash --posix` is no substitute:
  # bash >= 5.1 allows process substitution in POSIX mode, so it parses fine.
  repo="$(adopted_repo "$GATE_ENFORCE")"
  err_only /bin/sh "$CHECKER" --repo "$repo"
  echo "--- /bin/sh, un-neutered: rc=$RC err=[$(printf '%s' "$ERR" | head -c 120)]"
  [ "$RC" -eq 64 ]
  checker="$(mksandbox)"
  neuter "$checker" 'if shopt -qo posix 2>/dev/null; then' 'if false; then'
  err_only /bin/sh "$checker" --repo "$repo"
  echo "--- posix guard neutered: rc=$RC err=[$(printf '%s' "$ERR" | head -c 120)]"
  # shellcheck disable=SC2016  # the $ is for the inner /bin/sh, not this shell
  if /bin/sh -c '[ -n "${BASH_VERSION:-}" ]'; then
    # /bin/sh is bash (POSIX mode): neutered, the exit-0 bypass is back.
    [ "$RC" -eq 0 ]
    [ -z "$OUT" ]        # exit 0 with NO report: the bypass, demonstrated
  else
    # /bin/sh is not bash: the non-bash guard covers it, neutered or not — which
    # is why the POSIX-mode guard only has teeth on a bash-as-sh platform.
    [ "$RC" -eq 64 ]
    grep -qF "requires bash (run it with bash, not sh/dash/zsh)" <<<"$ERR"
    [ -z "$OUT" ]
  fi

  # (2) Symlink self-resolution (HIGH-2).
  repo="$(mkrepo "$GATE_ENFORCE")"
  marker="$repo/PWNED-target-resolver-ran"
  mkdir -p "$repo/scripts"
  hostile_resolver "$repo/scripts" "$marker"
  ln -s "$CHECKER" "$repo/scripts/verify-requirement-adoption.sh"
  err_only bash "$repo/scripts/verify-requirement-adoption.sh" --repo "$repo"
  [ ! -e "$marker" ]

  checker="$(mksandbox)"
  neuter "$checker" '_adopt_self="$(_adopt_resolve_self "${BASH_SOURCE[0]}")" \' '_adopt_self="${BASH_SOURCE[0]}" \'
  rm -f "$repo/scripts/verify-requirement-adoption.sh"
  ln -s "$checker" "$repo/scripts/verify-requirement-adoption.sh"
  err_only bash "$repo/scripts/verify-requirement-adoption.sh" --repo "$repo"
  echo "--- self-resolution neutered: rc=$RC"
  echo "$OUT"
  [ -e "$marker" ]       # the TARGET's resolver executed
  [ "$(jq -r '.adoption' <<<"$OUT")" = "warn" ]   # ...and chose the severity

  # (3) The root-contains-manifest refusal (HIGH-4, first half).
  repo="$BATS_TEST_TMPDIR/selfev$RANDOM"
  mkdir -p "$repo/.claude"
  printf '%s' "$GATE_ENFORCE" >"$repo/.claude/gate.json"
  selfev_manifest "$repo" '["."]' 9001
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  grep -qF "contains the manifest" <<<"$ERR"
  checker="$(mksandbox)"
  neuter "$checker" '  if [ -n "$_adopt_manifest_dir_abs" ]; then' '  if false; then'
  err_only bash "$checker" --repo "$repo"
  echo "--- manifest-root guard neutered: rc=$RC"
  refute_grep "contains the manifest" <<<"$ERR"

  # (4) The HARM, stated rather than implied — and the demonstration that SEVEN
  # independent constraints stand between a self-evidencing manifest and
  # `adopted: true`, which is itself the finding. Removed one at a time, each
  # still leaves the bypass closed; only with all seven gone does the manifest
  # become its own evidence again, for a repo that contains exactly one file.
  err_only bash "$checker" --repo "$repo"
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]       # root-contains-manifest, already gone

  neuter "$checker" "-name '*.bats' -o" "-name '*' -o"
  err_only bash "$checker" --repo "$repo"
  echo "--- + name scope neutered: rc=$RC adopted=$(jq -r '.adopted' <<<"$OUT")"
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]       # the .claude prune still holds

  neuter "$checker" "-name '.git' -o -name '.claude'" "-name '.git' -o -name '.git'"
  err_only bash "$checker" --repo "$repo"
  echo "--- + .claude prune neutered: rc=$RC adopted=$(jq -r '.adopted' <<<"$OUT")"
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]       # the explicit manifest exclusion still holds

  neuter "$checker" '! -path "$_adopt_manifest_abs" \' '! -path "/nonexistent-never-matches" \'
  err_only bash "$checker" --repo "$repo"
  echo "--- + manifest exclusion neutered: rc=$RC adopted=$(jq -r '.adopted' <<<"$OUT")"
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]       # the .json extension exclusion still holds

  neuter "$checker" "_ADOPT_EXCLUDED_EXTS='json yaml yml md txt csv'" "_ADOPT_EXCLUDED_EXTS='zzzz-never'"
  err_only bash "$checker" --repo "$repo"
  echo "--- + extension exclusion neutered: rc=$RC adopted=$(jq -r '.adopted' <<<"$OUT")"
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]       # the inode check still holds
  grep -qF "is the manifest itself" <<<"$ERR"

  neuter "$checker" 'if [ -z "$aliased" ] && [ -e "$_adopt_manifest" ] && [ "$f" -ef "$_adopt_manifest" ]; then' 'if [ -z "inode-check-neutered" ]; then'
  err_only bash "$checker" --repo "$repo"
  echo "--- + inode check neutered: rc=$RC adopted=$(jq -r '.adopted' <<<"$OUT")"
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]       # the comment-leader anchor still holds

  neuter "$checker" "_ADOPT_ANNOTATION='^[[:space:]]*(#+|/{2,}|/\\*+|\\*+|-{2,}|;+)[[:space:]]*@verifies" "_ADOPT_ANNOTATION='(^|[^[:alnum:]_])@verifies"
  err_only bash "$checker" --repo "$repo"
  echo "--- + leader anchor neutered: rc=$RC"
  echo "$OUT"
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]
  [ "$RC" -eq 0 ]
  jq -r '.annotated_files[0]' <<<"$OUT" | grep -qF "requirements.json"

  # (5) Test-root containment (the symlinked-root case).
  outside="$BATS_TEST_TMPDIR/outside-falsify$RANDOM"
  mkdir -p "$outside/sub"
  ann 9042 >"$outside/sub/borrowed.bats"
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9042"}],"test_roots":["link/sub"]}'
  ln -s "$outside" "$repo/link"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  grep -qF "resolves outside the repo" <<<"$ERR"

  checker="$(mksandbox)"
  neuter "$checker" '    "$_adopt_repo_abs"|"$_adopt_repo_abs"/*) ;;' '    *) ;;'
  err_only bash "$checker" --repo "$repo"
  echo "--- containment neutered: rc=$RC"
  refute_grep "resolves outside the repo" <<<"$ERR"
  [ "$(jq -r '.annotated_requirement_count' <<<"$OUT")" -eq 1 ]
}

@test "REQ-636: the extension, leader, symlink-manifest, inode and self-resolution guards are load-bearing" {
  local checker repo marker entry
  # AB#640 security round, BLOCKING-1/2 and MINOR-1. Each guard is removed ALONE
  # and the exploit it exists for is shown to come back — as adopted:true, or as
  # the target's resolver running — not merely as a missing message.

  # (1) The extension exclusion — a YAML file holding a line the grammar
  # accepts (a leader-prefixed comment), so the extension is all that refuses it.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  ann 9001 >"$repo/tests/test_data.yaml"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  checker="$(mksandbox)"
  neuter "$checker" "_ADOPT_EXCLUDED_EXTS='json yaml yml md txt csv'" "_ADOPT_EXCLUDED_EXTS='zzzz-never'"
  err_only bash "$checker" --repo "$repo"
  echo "--- extension exclusion neutered: rc=$RC"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]

  # (1b) The form-3 line-start anchor — the call shape as a TOML value.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf "name = '%s'\n" "$(itname 9001)" >"$repo/tests/test_data.toml"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  checker="$(mksandbox)"
  neuter "$checker" '|^[[:space:]]*(it|test|describe|specify)[[:space:]]*\(' '|(^|[^[:alnum:]_])(it|test|describe|specify)[[:space:]]*\('
  err_only bash "$checker" --repo "$repo"
  echo "--- form-3 anchor neutered: rc=$RC"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]

  # (2) The comment-leader anchor — a string literal in a real test file.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf 'const s = "x @%s REQ-%s";\n' 'verifies' 9001 >"$repo/tests/prose.test.js"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  checker="$(mksandbox)"
  neuter "$checker" "_ADOPT_ANNOTATION='^[[:space:]]*(#+|/{2,}|/\\*+|\\*+|-{2,}|;+)[[:space:]]*@verifies" "_ADOPT_ANNOTATION='(^|[^[:alnum:]_])@verifies"
  err_only bash "$checker" --repo "$repo"
  echo "--- leader anchor neutered: rc=$RC"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]

  # (3) The symlinked-manifest refusal, then (4) the inode check behind it. With
  # the refusal alone removed the inode check still catches the alias (a
  # symlinked manifest IS the same file), so the refusal's own differential is
  # its message; with both removed the reviewer's exploit is back verbatim.
  repo="$(mkrepo "$GATE_ENFORCE")"
  selfref_test_file "$repo"
  ln -s ../tests/manifest.test.js "$repo/.claude/requirements.json"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  grep -qF "is a symbolic link" <<<"$ERR"
  checker="$(mksandbox)"
  neuter "$checker" '  if [ -L "$_adopt_manifest" ]; then' '  if [ -z "symlink-refusal-neutered" ]; then'
  err_only bash "$checker" --repo "$repo"
  echo "--- symlink refusal neutered: rc=$RC"
  refute_grep "is a symbolic link" <<<"$ERR"
  [ "$RC" -eq 3 ]
  grep -qF "is the manifest itself" <<<"$ERR"
  neuter "$checker" 'if [ -z "$aliased" ] && [ -e "$_adopt_manifest" ] && [ "$f" -ef "$_adopt_manifest" ]; then' 'if [ -z "inode-check-neutered" ]; then'
  err_only bash "$checker" --repo "$repo"
  echo "--- + inode check neutered: rc=$RC"
  # Still refused: the manifest's `it('REQ-...')` sits mid-line inside a JSON
  # string, and form 3 now has to start its line. (Valid JSON cannot put a
  # grammar-shaped line at line start at all — `#`, `//` and `it(` are not JSON
  # tokens and a string cannot hold a raw newline — so this third layer is
  # what a JSON manifest meets even with both alias checks gone.)
  [ "$RC" -eq 3 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "false" ]
  neuter "$checker" '|^[[:space:]]*(it|test|describe|specify)[[:space:]]*\(' '|(^|[^[:alnum:]_])(it|test|describe|specify)[[:space:]]*\('
  err_only bash "$checker" --repo "$repo"
  echo "--- + form-3 anchor neutered: rc=$RC"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]

  # ...and the inode check, on the hard-link shape no path can see. Removed
  # alone, its OWN refusal disappears (the form-3 anchor still refuses, for the
  # reason above); removed together with that anchor, the alias is evidence.
  repo="$(mkrepo "$GATE_ENFORCE")"
  selfref_test_file "$repo"
  ln "$repo/tests/manifest.test.js" "$repo/.claude/requirements.json"
  err_only bash "$CHECKER" --repo "$repo"
  [ "$RC" -eq 3 ]
  grep -qF "is the manifest itself" <<<"$ERR"
  checker="$(mksandbox)"
  neuter "$checker" 'if [ -z "$aliased" ] && [ -e "$_adopt_manifest" ] && [ "$f" -ef "$_adopt_manifest" ]; then' 'if [ -z "inode-check-neutered" ]; then'
  err_only bash "$checker" --repo "$repo"
  echo "--- inode check neutered (hard link): rc=$RC"
  refute_grep "is the manifest itself" <<<"$ERR"
  [ "$RC" -eq 3 ]
  neuter "$checker" '|^[[:space:]]*(it|test|describe|specify)[[:space:]]*\(' '|(^|[^[:alnum:]_])(it|test|describe|specify)[[:space:]]*\('
  err_only bash "$checker" --repo "$repo"
  echo "--- + form-3 anchor neutered (hard link): rc=$RC"
  [ "$RC" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]

  # (5) Self-resolution, two layers. Byte-exact readlink removed: the walk stops
  # at the decoy, and the -ef guard STOPS (65) instead of picking that tree.
  # Then the -ef guard removed too: the target's resolver runs and chooses.
  repo="$(adopted_repo "$GATE_ENFORCE")"
  marker="$repo/PWNED-target-resolver-ran"
  hostile_resolver "$repo/scripts" "$marker"
  checker="$(mksandbox)"
  neuter "$checker" 'target="$(readlink -n "$src" && printf x)" || return 1' 'target="$(readlink "$src")" || return 1'
  entry="$(decoy_chain "$repo" "$checker")"
  err_only bash "$entry" --repo "$repo"
  echo "--- byte-exact readlink neutered: rc=$RC"; echo "$ERR"
  [ "$RC" -eq 65 ]
  grep -qF "which is not the file being executed" <<<"$ERR"
  [ ! -e "$marker" ]
  neuter "$checker" '[ "$_adopt_self" -ef "${BASH_SOURCE[0]}" ] \' 'true \'
  err_only bash "$entry" --repo "$repo"
  echo "--- + -ef self guard neutered: rc=$RC"
  [ -e "$marker" ]       # the TARGET's resolver executed
  [ "$(jq -r '.adoption' <<<"$OUT")" = "warn" ]   # ...and chose the severity
}

@test "REQ-636: the --quiet and severity guards are load-bearing" {
  local checker repo

  # --quiet must not be able to delete a warning (MEDIUM-1).
  repo="$(mkrepo "$GATE_WARN")"
  err_only bash "$CHECKER" --repo "$repo" --quiet
  [ -n "$ERR" ]
  checker="$(mksandbox)"
  neuter "$checker" '_adopt_announce() {' '_adopt_announce() { if [ "$_adopt_quiet" -eq 1 ]; then return 0; fi'
  err_only bash "$checker" --repo "$repo" --quiet
  echo "--- announce silenced: rc=$RC err=[$ERR]"
  [ "$RC" -eq 0 ]
  [ -z "$ERR" ]

  # The severity fail-closed (an unanswering resolver).
  checker="$(mksandbox)"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$checker")/governance-profile.sh"
  repo="$(adopted_repo "$GATE_ENFORCE")"
  err_only bash "$checker" --repo "$repo"
  [ "$RC" -eq 65 ]
  grep -qF "no 'adoption' dial" <<<"$ERR"

  checker="$(mksandbox)"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$checker")/governance-profile.sh"
  neuter "$checker" '  enforce|warn) ;;' '  enforce|warn|"") ;;'
  err_only bash "$checker" --repo "$repo"
  echo "--- severity guard neutered: rc=$RC"
  refute_grep "no 'adoption' dial" <<<"$ERR"
  [ "$RC" -eq 0 ]        # it would have PROCEEDED on an unknown posture
}

# --- the dogfood, against an INDEPENDENT oracle -----------------------------

@test "REQ-636: THIS repository passes its own adoption gate in enforce mode" {
  err_only bash "$CHECKER" --repo "$REPO_ROOT"
  echo "$ERR"
  [ "$RC" -eq 0 ]

  [ "$(jq -r '.adoption' <<<"$OUT")" = "enforce" ]
  [ "$(jq -r '.rung' <<<"$OUT")" = "R3" ]
  [ "$(jq -r '.adopted' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.manifest_usable' <<<"$OUT")" = "true" ]
  [ "$(jq -r '.scan_incomplete' <<<"$OUT")" = "false" ]
  [ "$(jq -r '.unmapped_requirements | length' <<<"$OUT")" -eq 0 ]
  [ "$(jq -r '.undeclared_requirements | length' <<<"$OUT")" -eq 0 ]
  # Non-vacuous: the suite really does name requirements, and the manifest
  # really does declare them. Both counts being 0 would satisfy every set
  # comparison above while proving nothing.
  [ "$(jq -r '.declared_requirement_count' <<<"$OUT")" -gt 20 ]
  [ "$(jq -r '.annotated_test_count' <<<"$OUT")" -gt 20 ]
}

@test "REQ-636: the committed manifest matches an INDEPENDENT harvest, not the scanner that wrote it" {
  local expected declared
  # The circularity the functional review caught: .claude/requirements.json was
  # generated by the same _adopt_scan the checker uses, so the dogfood above
  # compared the scanner to itself. Any id the scanner systematically MISSED
  # (REQ-553, named only in TAP test names) was absent from both sides and the
  # comparison stayed green while the gate was wrong.
  #
  # So the oracle here is a DIFFERENT mechanism: a plain `grep -r --include`
  # pipeline written in this test, with its own regexes, over the repo's
  # declared test roots. It shares no code with the checker. The comment form
  # is a `#` comment at line start — the only leader a .bats file has — which
  # is the leader-anchored grammar (BLOCKING-1) spelled independently.
  expected="$(
    {
      grep -rhoE '^[[:space:]]*#+[[:space:]]*@verifies[[:space:]]+REQ-[0-9]+' \
        --include='*.bats' "$REPO_ROOT/tests" || true
      grep -rhoE '^[[:space:]]*@test[[:space:]]+"REQ-[0-9]+:' \
        --include='*.bats' "$REPO_ROOT/tests" || true
    } | grep -oE 'REQ-[0-9]+' | LC_ALL=C sort -u
  )"
  declared="$(jq -r '.requirements[].id' "$REPO_ROOT/.claude/requirements.json" | LC_ALL=C sort -u)"

  echo "--- independent oracle: $(printf '%s\n' "$expected" | wc -l | tr -d ' ') id(s)"
  echo "--- committed manifest: $(printf '%s\n' "$declared" | wc -l | tr -d ' ') id(s)"
  diff <(printf '%s\n' "$expected") <(printf '%s\n' "$declared")

  # And the oracle is not vacuous: it must find the id that exposed the bug.
  grep -qx 'REQ-553' <<<"$expected"
  grep -qx 'REQ-553' <<<"$declared"
}
