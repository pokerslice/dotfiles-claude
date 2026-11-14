#!/usr/bin/env bats
# @verifies REQ-995
# REQ-995 — for an item that delivers requirement behaviour, the Test Author
# records failing expectations from the Requirement BEFORE the Implementer is
# dispatched, and the drain records which of them failed against the base.
#
# Two halves, one test file:
#   * the MECHANICAL half — scripts/drain/check-spec-pass.sh judges git history
#     (spec-first, test-only, descends, linear). Exercised here against
#     throwaway git repos built in the test's own temp dir, with every git
#     identity/hook setting passed explicitly (no ambient git config).
#   * the PROCESS half — the order of dispatch, the `spec_pass` record (red /
#     pre-satisfied), the review brief, the exempt `n/a (<reason>)` record and
#     the proposal body live in skill prose. They are pinned by specific
#     load-bearing statements; every pin fails on an EMPTY extraction (AB#929):
#     the prose is first proven non-empty, then the statement is required.
#
# Tests are named after the scenario of REQ-995 they prove.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
CHECK="${REPO_ROOT}/scripts/drain/check-spec-pass.sh"
SKILL="${REPO_ROOT}/home/skills/drain/SKILL.md"
DISPATCH="${REPO_ROOT}/home/skills/drain/references/dispatch.md"
HANDOFF="${REPO_ROOT}/home/skills/drain/references/handoff.md"
TESTWRITER="${REPO_ROOT}/home/agents/test-writer.md"
IMPLEMENTER="${REPO_ROOT}/home/agents/implementer.md"

setup() {
  T="$(mktemp -d "${TMPDIR:-/tmp}/req995.XXXXXX")"
  R="$T/repo"
  mkdir -p "$R"
  git -C "$R" init -q
  BASE=""
}

teardown() {
  [ -z "${T:-}" ] || rm -rf -- "$T"
}

# --- fixture helpers ----------------------------------------------------------

# g ARGS... — git in the fixture repo with identity, hooks and signing explicit.
g() {
  git -C "$R" -c user.name=Fixture -c user.email=fixture@example.invalid \
    -c core.hooksPath=/dev/null -c commit.gpgsign=false -c core.autocrlf=false "$@"
}

# put PATH CONTENT — write a file in the fixture worktree (creating dirs).
put() {
  mkdir -p "$(dirname "$R/$1")"
  printf '%s\n' "$2" >"$R/$1"
}

# commit MSG — stage everything and commit.
commit() {
  g add -A
  g commit -q -m "$1"
}

sha() { g rev-parse --verify HEAD; }

# mk_base [MANIFEST_JSON] — a base commit with a test file, a source file and,
# when given, the requirements manifest.
mk_base() {
  put README.md "fixture"
  put tests/existing.bats "old"
  put src/app.sh "app"
  if [ -n "${1:-}" ]; then
    put .claude/requirements.json "$1"
  fi
  commit base
  BASE="$(sha)"
}

# check SPEC HEAD [BASE] — run the checker; sets RC, OUT (stdout JSON), ERR.
check() {
  RC=0
  OUT="$(bash "$CHECK" --worktree "$R" --base "${3:-$BASE}" --spec "$1" --head "$2" 2>"$T/err")" || RC=$?
  ERR="$(cat "$T/err")"
}

# violation_rules — the sorted, comma-joined rule names in OUT.
violation_rules() {
  printf '%s' "$OUT" | jq -r '[.violations[].rule] | unique | join(",")'
}

# --- Scenario: Expectations are recorded before the implementation -------------

@test "REQ-995: Expectations are recorded before the implementation - spec commit alone is the accepted shape" {
  mk_base
  put tests/requirements/req-1.bats "spec"
  commit "test(spec): expectations"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 0 ]
  [ "$(printf '%s' "$OUT" | jq -r '.accepted')" = "true" ]
  [ "$(printf '%s' "$OUT" | jq -r '.spec_paths | length')" = "1" ]
  [ "$(printf '%s' "$OUT" | jq -r '.spec_paths[0]')" = "tests/requirements/req-1.bats" ]
  [ "$(printf '%s' "$OUT" | jq -r '.violations | length')" = "0" ]
}

@test "REQ-995: Expectations are recorded before the implementation - every implementation revision descends from the spec commit" {
  mk_base
  put tests/requirements/req-1.bats "spec"
  commit "test(spec): expectations"
  SPEC="$(sha)"
  put src/app.sh "impl 1"
  commit "feat: first"
  put src/new.sh "impl 2"
  commit "feat: second"
  check "$SPEC" "$(sha)"
  [ "$RC" -eq 0 ]
  [ "$(printf '%s' "$OUT" | jq -r '.commits')" = "3" ]
  [ "$(printf '%s' "$OUT" | jq -r '.accepted')" = "true" ]
}

@test "REQ-995: Expectations are recorded before the implementation - an implementation revision that predates the spec commit is refused" {
  mk_base
  put src/app.sh "impl first"
  commit "feat: implementation first"
  put tests/requirements/req-1.bats "spec"
  commit "test(spec): too late"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 3 ]
  [ "$(printf '%s' "$OUT" | jq -r '.accepted')" = "false" ]
  case "$(violation_rules)" in *spec-first*) ;; *) false ;; esac
  [[ "$ERR" == *"spec-first"* ]]
}

@test "REQ-995: Expectations are recorded before the implementation - a commit that does not descend from the spec commit is refused" {
  mk_base
  g checkout -q -b side
  put src/side.sh "side impl"
  commit "feat: side"
  SIDE="$(sha)"
  g checkout -q -
  g checkout -q -b specline
  put tests/requirements/req-1.bats "spec"
  commit "test(spec): expectations"
  SPEC="$(sha)"
  # head is on the other line: the spec commit is not an ancestor of head
  check "$SPEC" "$SIDE"
  [ "$RC" -eq 3 ]
  case "$(violation_rules)" in *descends*) ;; *) false ;; esac
}

@test "REQ-995: Expectations are recorded before the implementation - merge history is refused rather than guessed at" {
  mk_base
  g checkout -q -b side
  put src/side.sh "side impl"
  commit "feat: side"
  g checkout -q -
  g checkout -q -b specline
  put tests/requirements/req-1.bats "spec"
  commit "test(spec): expectations"
  SPEC="$(sha)"
  g merge -q --no-ff -m "merge side" side
  check "$SPEC" "$(sha)"
  [ "$RC" -eq 3 ]
  case "$(violation_rules)" in *linear*) ;; *) false ;; esac
}

@test "REQ-995: Expectations are recorded before the implementation - a spec commit that records no expectation is refused" {
  mk_base
  g commit -q --allow-empty -m "test(spec): nothing"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 3 ]
  case "$(violation_rules)" in *test-only*) ;; *) false ;; esac
}

# --- Scenario: The Test Author records expectations without the implementation --

@test "REQ-995: The Test Author records expectations without the implementation - a spec commit touching a non-test path is refused" {
  mk_base
  put tests/requirements/req-1.bats "spec"
  put src/app.sh "implementation smuggled into the spec commit"
  commit "test(spec): with impl"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 3 ]
  [ "$(printf '%s' "$OUT" | jq -r '.accepted')" = "false" ]
  [ "$(violation_rules)" = "test-only" ]
  # the offending path is named, the legitimate one is not a violation
  [ "$(printf '%s' "$OUT" | jq -r '[.violations[].detail | select(contains("src/app.sh"))] | length')" = "1" ]
  [ "$(printf '%s' "$OUT" | jq -r '[.violations[].detail | select(contains("tests/requirements/req-1.bats"))] | length')" = "0" ]
}

@test "REQ-995: The Test Author records expectations without the implementation - deleting a test is refused" {
  mk_base
  g rm -q tests/existing.bats
  put tests/requirements/req-1.bats "spec"
  commit "test(spec): deletes a test"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 3 ]
  [ "$(violation_rules)" = "test-only" ]
  [ "$(printf '%s' "$OUT" | jq -r '[.violations[].detail | select(contains("tests/existing.bats"))] | length')" = "1" ]
}

@test "REQ-995: The Test Author records expectations without the implementation - modifying an existing test is accepted" {
  mk_base
  put tests/existing.bats "extended"
  commit "test(spec): extend"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 0 ]
  [ "$(printf '%s' "$OUT" | jq -r '.spec_paths[0]')" = "tests/existing.bats" ]
}

@test "REQ-995: The Test Author records expectations without the implementation - a symlink under a test root is refused" {
  mk_base
  mkdir -p "$R/tests"
  ln -s ../src/app.sh "$R/tests/link.bats"
  commit "test(spec): symlink"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 3 ]
  [ "$(violation_rules)" = "test-only" ]
}

@test "REQ-995: The Test Author records expectations without the implementation - the spec commit cannot widen the test roots itself" {
  mk_base '{"test_roots":["tests"],"requirements":[]}'
  put .claude/requirements.json '{"test_roots":["tests","src"],"requirements":[]}'
  put src/app.sh "implementation"
  commit "test(spec): widens roots then writes src"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 3 ]
  [ "$(printf '%s' "$OUT" | jq -r '.test_roots_source')" = "base:.claude/requirements.json" ]
  [ "$(printf '%s' "$OUT" | jq -r '.test_roots | join(",")')" = "tests" ]
  [ "$(printf '%s' "$OUT" | jq -r '[.violations[].detail | select(contains("src/app.sh"))] | length')" = "1" ]
  [ "$(printf '%s' "$OUT" | jq -r '[.violations[].detail | select(contains(".claude/requirements.json"))] | length')" = "1" ]
}

@test "REQ-995: The Test Author records expectations without the implementation - test roots come from the base manifest" {
  mk_base '{"test_roots":["checks"],"requirements":[]}'
  put checks/req-1.bats "spec"
  commit "test(spec): in the declared root"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 0 ]
  [ "$(printf '%s' "$OUT" | jq -r '.test_roots | join(",")')" = "checks" ]

  g reset -q --hard "$BASE"
  put tests/req-1.bats "spec"
  commit "test(spec): under the default root the base manifest no longer names"
  SPEC2="$(sha)"
  check "$SPEC2" "$SPEC2"
  [ "$RC" -eq 3 ]
  [ "$(violation_rules)" = "test-only" ]
}

@test "REQ-995: The Test Author records expectations without the implementation - a base with no manifest uses the default roots" {
  mk_base
  put tests/req-1.bats "spec"
  commit "test(spec): default root"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 0 ]
  [ "$(printf '%s' "$OUT" | jq -r '.test_roots_source')" = "default" ]
  [ "$(printf '%s' "$OUT" | jq -r '.test_roots | join(",")')" = "tests,test,spec" ]
}

# --- fail-closed argument and object handling (the check never says "in order"
#     when it could not tell) ---------------------------------------------------

@test "REQ-995: a malformed argument is a usage error (64), never accepted" {
  mk_base
  put tests/req-1.bats "spec"
  commit "test(spec)"
  SPEC="$(sha)"
  local short="${SPEC:0:12}" upper
  upper="$(printf '%s' "$SPEC" | tr 'a-f' 'A-F')"

  check "$short" "$SPEC"
  [ "$RC" -eq 64 ]
  check "HEAD" "$SPEC"
  [ "$RC" -eq 64 ]
  check "$upper" "$SPEC"
  [ "$RC" -eq 64 ]
  check "$SPEC" "refs/heads/main"
  [ "$RC" -eq 64 ]
  check "$SPEC" "$SPEC" "$short"
  [ "$RC" -eq 64 ]

  RC=0
  bash "$CHECK" --worktree "$R" --base "$BASE" --spec "$SPEC" >/dev/null 2>&1 || RC=$?
  [ "$RC" -eq 64 ]
  RC=0
  bash "$CHECK" --worktree "$R" --base "$BASE" --spec "$SPEC" --head "$SPEC" --bogus >/dev/null 2>&1 || RC=$?
  [ "$RC" -eq 64 ]
}

@test "REQ-995: an unresolvable or non-commit object fails closed (65)" {
  mk_base
  put tests/req-1.bats "spec"
  commit "test(spec)"
  SPEC="$(sha)"
  local missing tree
  missing="$(printf 'a%.0s' $(seq 1 40))"
  tree="$(g rev-parse --verify "${SPEC}^{tree}")"

  check "$missing" "$SPEC"
  [ "$RC" -eq 65 ]
  [ -z "$OUT" ]
  check "$tree" "$SPEC"
  [ "$RC" -eq 65 ]
  check "$SPEC" "$SPEC" "$missing"
  [ "$RC" -eq 65 ]

  RC=0
  bash "$CHECK" --worktree "$T/not-a-directory" --base "$BASE" --spec "$SPEC" --head "$SPEC" >/dev/null 2>&1 || RC=$?
  [ "$RC" -eq 65 ]
  mkdir -p "$T/plain"
  RC=0
  (cd "$T/plain" && GIT_CEILING_DIRECTORIES="$T" bash "$CHECK" --worktree "$T/plain" --base "$BASE" --spec "$SPEC" --head "$SPEC") >/dev/null 2>&1 || RC=$?
  [ "$RC" -eq 65 ]
}

@test "REQ-995: a malformed test_roots in the base manifest fails closed (65)" {
  mk_base '{"test_roots":["../outside"],"requirements":[]}'
  put tests/req-1.bats "spec"
  commit "test(spec)"
  SPEC="$(sha)"
  check "$SPEC" "$SPEC"
  [ "$RC" -eq 65 ]
  [ -z "$OUT" ]
}

# --- the process half: pins on the skill prose ---------------------------------

# flat FILE — the file with newlines and runs of spaces collapsed to one space,
# so a pin does not depend on where a paragraph wraps.
flat() { tr '\n' ' ' <"$1" | sed 's/  */ /g'; }

# pin FILE STATEMENT — FILE is non-empty and contains STATEMENT. A missing or
# empty file, or an empty STATEMENT, fails: there is no vacuous pass.
pin() {
  local file="$1" statement="$2" text
  [ -n "$statement" ] || return 1
  [ -s "$file" ] || return 1
  text="$(flat "$file")"
  [ -n "$text" ] || return 1
  [[ "$text" == *"$statement"* ]] || return 1
}

@test "REQ-995: Expectations are recorded before the implementation - the drain dispatches the Test Author before the writer, and the order is documented" {
  pin "$SKILL" '**Expectations come before the implementation** (REQ-995).'
  pin "$SKILL" 'dispatch the `test-writer` into the worktree, before any implementation commit.'
  pin "$SKILL" '3. **Writer** — the implementer or debugger, as above. The spec-pass tests are its target, not its to edit.'
  pin "$SKILL" '4. **Binding pass.** The `test-writer` again'
  pin "$DISPATCH" 'dispatches **test-writer (spec pass) → implementer or debugger → test-writer (binding pass)**.'
  pin "$DISPATCH" 'before any implementation commit'
  # the history check runs before the writer is dispatched, and again before the push
  pin "$SKILL" 'STOP for the item (§ 3), here before the writer is dispatched and again at § 2f'
  pin "$SKILL" 'bash "$HARNESS/scripts/drain/check-spec-pass.sh" --worktree "$WS" --base "$spec_base" --spec "$spec" --head "$tip"'
  pin "$SKILL" 're-run § 2c'"'"'s spec-pass check against the worktree'"'"'s `HEAD`'
  [ -x "$CHECK" ] || [ -f "$CHECK" ]
}

@test "REQ-995: Expectations are recorded before the implementation - each expectation names the scenario it comes from" {
  pin "$SKILL" 'It writes one test per Behavior scenario, named after the scenario and tagged `@verifies`'
  pin "$SKILL" 'its report names each test with its scenario.'
  pin "$TESTWRITER" 'Write **one test per Behavior scenario**, named after the scenario and tagged `@verifies REQ-<id>`'
  pin "$TESTWRITER" 'name each test with its scenario in your report'
  pin "$IMPLEMENTER" '**Spec-pass tests are your target.**'
  pin "$IMPLEMENTER" 'They are not yours to edit'
}

@test "REQ-995: A recorded expectation fails before the change - the drain records red and pre-satisfied per test" {
  pin "$SKILL" 'run the validated `verify_command` at the spec commit and read each named test'"'"'s own result from the runner'"'"'s per-test output'
  pin "$SKILL" 'a failing test is `red` (it constrains the change), a passing one `pre-satisfied`'
  pin "$SKILL" 'a named test missing from the output is a STOP, never either.'
  pin "$SKILL" 'Write `spec_pass` (`handoff.md`) into the in-session record and every later handoff for the item.'
  pin "$HANDOFF" '`red` (it failed against the system before the change, so it constrains the change)'
  pin "$HANDOFF" '`pre-satisfied` (it already passed)'
  pin "$HANDOFF" '| red <test name>'
  pin "$HANDOFF" '| pre-satisfied <test name>'
  pin "$HANDOFF" 'every dispatch after the spec pass carries it'
}

@test "REQ-995: A recorded expectation fails before the change - the Reviewer is named each pre-satisfied expectation" {
  pin "$SKILL" 'Its brief carries the item'"'"'s `spec_pass` (§ 2c) and names each `pre-satisfied` spec-pass test'
  pin "$SKILL" 'the reviewer says whether it proves its scenario at all'
  pin "$HANDOFF" 'the reviewer is named the `pre-satisfied` ones'
}

@test "REQ-995: The Test Author records expectations without the implementation - the brief carries the Requirement and the Goal, not the Approach" {
  pin "$SKILL" 'Record `spec_base`, the worktree'"'"'s `HEAD` (a full sha), then dispatch the `test-writer` into the worktree'
  pin "$SKILL" 'not the Approach: the Requirement and the system as it was are its only sources.'
  pin "$TESTWRITER" 'Spec pass — before any implementation exists.'
  pin "$TESTWRITER" 'There is no implementation to read'
  pin "$TESTWRITER" 'the item'"'"'s Approach is not yours to read either'
  pin "$TESTWRITER" 'Commit the tests **alone**, as `test(spec): …`, adding or modifying test files only'
  pin "$TESTWRITER" 'do not stub the implementation to make it pass'
  pin "$SKILL" 'it adds or modifies only files under a test root'
}

@test "REQ-995: Work that delivers no requirement behaviour records why it has no expectations - the exempt record states the reason" {
  pin "$SKILL" 'Any other item records `spec_pass: n/a (<reason>)`'
  pin "$SKILL" '`no Satisfies`, or `class <class> has no test-writer row`'
  pin "$SKILL" 'and skips the spec pass and its check.'
  pin "$SKILL" 'whose `Satisfies` is not `N/A`'
  pin "$HANDOFF" 'Every other item carries `n/a (<reason>)`, the reason one of `no Satisfies` or `class <class> has no test-writer row`.'
  pin "$DISPATCH" 'Every other item records `spec_pass: n/a (<reason>)` and keeps the order above.'
}

@test "REQ-995: Work that delivers no requirement behaviour records why it has no expectations - the proposal body states it" {
  pin "$SKILL" 'unless the item'"'"'s `spec_pass` is `n/a`, re-run § 2c'"'"'s spec-pass check'
  pin "$SKILL" 'The proposal body states `spec_pass` as the spec commit with its count of `red` and `pre-satisfied` tests, or `n/a (<reason>)` — never a test'"'"'s name.'
}

@test "REQ-995: the pin helper fails on an empty extraction" {
  : >"$T/empty.md"
  run pin "$T/empty.md" 'anything'
  [ "$status" -ne 0 ]
  run pin "$SKILL" ''
  [ "$status" -ne 0 ]
  run pin "$T/missing.md" 'anything'
  [ "$status" -ne 0 ]
  run pin "$SKILL" 'a statement that is certainly not in the drain skill 7c1e9'
  [ "$status" -ne 0 ]
}
