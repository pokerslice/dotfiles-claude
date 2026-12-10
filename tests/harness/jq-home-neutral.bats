#!/usr/bin/env bats
# AB#1054 — every harness jq call runs without the user's ~/.jq.
#
# jq loads $HOME/.jq into every program it compiles, and a definition there
# replaces a builtin. The harness's hooks and scripts call jq as a bare command,
# so a ~/.jq could change a gate's verdict. The fix is one neutral `jq` shell
# function (home/hooks/jq-neutral.sh) that runs `HOME=/dev/null command jq`, sourced
# by every jq-using shell file, and a validate-config section that holds that.
#
# @verifies REQ-384
# Actor: the Operator, whose ~/.jq is hostile (or just broken); task: run the
# harness's gates; question: does each answer exactly as under a clean HOME?
#
# Every subject is run under a clean HOME and under a HOME whose .jq is a syntax
# error (an un-neutralised jq exits 3 there). The test's own jq calls never see
# the poisoned HOME: only the subject's environment carries it.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
HOOKS="${REPO_ROOT}/home/hooks"
RECORD_SH="${REPO_ROOT}/scripts/onboard/record.sh"
RESOLVER_SH="${REPO_ROOT}/scripts/governance-profile.sh"
SECTION="jq runs HOME-neutral (AB#1054)"

setup() {
  CLEAN_HOME="${BATS_TEST_TMPDIR}/clean-home"
  BAD_HOME="${BATS_TEST_TMPDIR}/syntax-home"
  TRUE_HOME="${BATS_TEST_TMPDIR}/true-home"
  mkdir -p "$CLEAN_HOME" "$BAD_HOME" "$TRUE_HOME"
  printf '%s\n' 'def (((' >"${BAD_HOME}/.jq"
  printf '%s\n' 'def test($re): true;' >"${TRUE_HOME}/.jq"
  # hermetic git, as the gate-hooks suites: this machine's system gitconfig is not
  # neutralised by HOME alone
  export GIT_CONFIG_GLOBAL="${BATS_TEST_TMPDIR}/absent.gitconfig"
  export GIT_CONFIG_NOSYSTEM=1
  unset CLAUDE_GATE_OVERRIDE RUNNER_ID CLAUDE_SESSION_ID CLAUDE_CONFIG_DIR
}

# --- fixtures -----------------------------------------------------------------

# A git project that declares protected paths and has no work-item context.
mk_gated() {
  local r="$1"
  mkdir -p "$r/.claude" "$r/home/hooks"
  git init -q "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  printf '{"protected":["home/**","scripts/**"]}\n' >"$r/.claude/gate.json"
  printf 'x\n' >"$r/readme.md"
  git -C "$r" add -f .claude/gate.json readme.md
  git -C "$r" commit -q -m fixture
}

# A repo whose default branch is `trunk`, published to a local bare origin.
mk_trunk() {
  local r="$1"
  git init -q --bare -b trunk "$r.origin.git"
  git init -q -b trunk "$r"
  git -C "$r" config user.email tester@example.com
  git -C "$r" config user.name Tester
  git -C "$r" config commit.gpgsign false
  git -C "$r" commit -q --allow-empty -m init
  git -C "$r" remote add origin "$r.origin.git"
  git -C "$r" push -q origin trunk
  git -C "$r" remote set-head origin -a >/dev/null
}

# as_home <home> <cwd> <stdin-file> <command...> — run the command from <cwd> with
# HOME=<home>, stdout and stderr together; sets RC and OUT, with <home> and the
# scratch root named out of the text so two homes' answers can be compared.
as_home() {
  local h="$1" cwd="$2" in="$3"; shift 3
  RC=0
  OUT="$(cd "$cwd" && env HOME="$h" "$@" <"$in" 2>&1)" || RC=$?
  OUT="${OUT//$h/<HOME>}"
  OUT="${OUT//${BATS_TEST_TMPDIR}/<T>}"
}

# same_answer <bad-home> <cwd> <stdin-file> <command...> — the command answers
# under <bad-home> exactly as under a clean HOME; leaves CLEAN_RC/CLEAN_OUT set.
same_answer() {
  local bad="$1"; shift
  as_home "$CLEAN_HOME" "$@"
  CLEAN_RC="$RC"; CLEAN_OUT="$OUT"
  as_home "$bad" "$@"
  [ "$RC" -eq "$CLEAN_RC" ] || { echo "exit status: clean=$CLEAN_RC poisoned=$RC"; echo "clean: $CLEAN_OUT"; echo "poisoned: $OUT"; return 1; }
  [ "$OUT" = "$CLEAN_OUT" ] || { echo "clean:    $CLEAN_OUT"; echo "poisoned: $OUT"; return 1; }
}

# edit_input <repo> — writes the PreToolUse JSON for an edit of a protected path,
# and prints its file name.
edit_input() {
  printf '{"tool_name":"Edit","tool_input":{"file_path":"%s/home/hooks/x.sh"}}' "$1" >"${BATS_TEST_TMPDIR}/edit.json"
  printf '%s' "${BATS_TEST_TMPDIR}/edit.json"
}

# --- the edit gate -----------------------------------------------------------

# @verifies REQ-384
@test "REQ-384: a ~/.jq that is a syntax error does not change the edit gate's denial of a protected path" {
  local r="${BATS_TEST_TMPDIR}/gated" in
  mk_gated "$r"
  in="$(edit_input "$r")"
  same_answer "$BAD_HOME" "$r" "$in" "$HOOKS/gate-tracked-edit.sh"
  # the shared answer is a real denial of this path, not a shared failure
  [ "$CLEAN_RC" -eq 2 ] || { echo "clean exit $CLEAN_RC: $CLEAN_OUT"; false; }
  grep -qF "home/hooks/x.sh" <<<"$CLEAN_OUT" || { echo "$CLEAN_OUT"; false; }
}

# @verifies REQ-384
@test "REQ-384: a ~/.jq that redefines test to always be true does not let a protected edit through" {
  local r="${BATS_TEST_TMPDIR}/gated" in
  mk_gated "$r"
  in="$(edit_input "$r")"
  same_answer "$TRUE_HOME" "$r" "$in" "$HOOKS/gate-tracked-edit.sh"
  [ "$CLEAN_RC" -eq 2 ] || { echo "clean exit $CLEAN_RC: $CLEAN_OUT"; false; }
  # and the planted definition really is live for an un-neutralised jq, so the
  # case above is not vacuous
  [ "$(cd "$r" && HOME="$TRUE_HOME" command jq -n '"abc" | test("^z")')" = "true" ]
}

# --- the default-branch guard --------------------------------------------------

# @verifies REQ-384
@test "REQ-384: a ~/.jq that is a syntax error does not change the default-branch guard's refusal of a commit on the default branch" {
  local r="${BATS_TEST_TMPDIR}/trunkrepo"
  mk_trunk "$r"
  printf '{"tool_name":"Bash","tool_input":{"command":"git commit -m wip"}}' >"${BATS_TEST_TMPDIR}/guard.json"
  same_answer "$BAD_HOME" "$r" "${BATS_TEST_TMPDIR}/guard.json" "$HOOKS/guard-default-branch.sh"
  [ "$CLEAN_RC" -eq 2 ] || { echo "clean exit $CLEAN_RC: $CLEAN_OUT"; false; }
}

# --- onboarding record validation ----------------------------------------------

# @verifies REQ-384
@test "REQ-384: a ~/.jq that is a syntax error does not change record.sh validate - a valid record is accepted" {
  local f="${BATS_TEST_TMPDIR}/ok.json"
  printf '{"schema":"onboarding/v1","harness_release":"v1","governance":{"rung":"adopting","chosen_by":"Ola Operator","chosen_at":"2026-01-02T03:04:05Z"},"legacy":[]}\n' >"$f"
  same_answer "$BAD_HOME" "$BATS_TEST_TMPDIR" /dev/null bash "$RECORD_SH" validate --file "$f"
  [ "$CLEAN_RC" -eq 0 ] || { echo "clean exit $CLEAN_RC: $CLEAN_OUT"; false; }
}

# @verifies REQ-384
@test "REQ-384: a ~/.jq that is a syntax error does not change record.sh validate - an invalid record is refused with the same reason" {
  local f="${BATS_TEST_TMPDIR}/bad.json"
  printf '{"schema":"onboarding/v1","harness_release":"v1","governance":{"rung":"not-a-rung","chosen_by":"Ola Operator","chosen_at":"2026-01-02T03:04:05Z"},"legacy":[]}\n' >"$f"
  same_answer "$BAD_HOME" "$BATS_TEST_TMPDIR" /dev/null bash "$RECORD_SH" validate --file "$f"
  [ "$CLEAN_RC" -eq 1 ] || { echo "clean exit $CLEAN_RC: $CLEAN_OUT"; false; }
  grep -qF "onboard-record:" <<<"$CLEAN_OUT" || { echo "$CLEAN_OUT"; false; }
}

# --- the governance resolver ---------------------------------------------------

# @verifies REQ-384
@test "REQ-384: a ~/.jq that is a syntax error does not change the posture governance-profile.sh --gate-file resolves" {
  local g="${BATS_TEST_TMPDIR}/gate.json"
  printf '{"governance":"governed","protected":["src/**"]}\n' >"$g"
  same_answer "$BAD_HOME" "$BATS_TEST_TMPDIR" /dev/null bash "$RESOLVER_SH" --gate-file "$g"
  [ "$CLEAN_RC" -eq 0 ] || { echo "clean exit $CLEAN_RC: $CLEAN_OUT"; false; }
  [ "$(jq -r '.profile' <<<"$CLEAN_OUT")" = "governed" ] || { echo "$CLEAN_OUT"; false; }
}

# --- presence checks look for the binary ---------------------------------------

@test "hook_require_jq reports jq missing when only a shell function named jq exists and no jq binary is on PATH (supporting, proves no scenario)" {
  local empty="${BATS_TEST_TMPDIR}/empty-bin"
  mkdir -p "$empty"
  run bash -c '
    jq() { :; }
    source "$1/lib.sh"
    PATH="$2"
    hook_require_jq probe-hook
  ' _ "$HOOKS" "$empty"
  [ "$status" -ne 0 ] || { echo "hook_require_jq said jq is present: $output"; false; }
  grep -qF "jq is not on PATH" <<<"$output" || { echo "$output"; false; }
}

# --- mutation: the behavioural proof and the validate-config section have teeth --

# section_lines <file> — the lines of the validate-config section.
section_lines() {
  awk -v t="== ${SECTION} ==" '$0==t{f=1;next} f&&/^== /{exit} f' "$1"
}

# @verifies REQ-384
# @verifies REQ-481
@test "REQ-384: removing the jq-neutral source line from a hook turns both the behavioural check and the validate-config section red" {
  local s="${BATS_TEST_TMPDIR}/scratch" f
  mkdir -p "$s"
  git -C "$REPO_ROOT" archive HEAD | tar -x -C "$s"
  # the change under test ships the neutral file, and a hook reaches it
  [ -f "$s/home/hooks/jq-neutral.sh" ] || { echo "home/hooks/jq-neutral.sh is missing from the tree"; false; }
  grep -q 'jq-neutral' "$s/home/hooks/lib.sh" || { echo "home/hooks/lib.sh does not source jq-neutral.sh"; false; }

  # (a) as shipped: the gate answers alike under the poisoned HOME, and the section holds
  local r="${BATS_TEST_TMPDIR}/gated" in
  mk_gated "$r"
  in="$(edit_input "$r")"
  same_answer "$BAD_HOME" "$r" "$in" "$s/home/hooks/gate-tracked-edit.sh"
  [ "$CLEAN_RC" -eq 2 ]
  git -C "$s" init -q
  git -C "$s" add -A
  git -C "$s" -c user.email=t@example.com -c user.name=T -c commit.gpgsign=false commit -q -m scratch
  as_home "$CLEAN_HOME" "$s" /dev/null bash scripts/validate-config.sh
  printf '%s\n' "$OUT" >"${BATS_TEST_TMPDIR}/vc-before.txt"
  [ -n "$(section_lines "${BATS_TEST_TMPDIR}/vc-before.txt")" ] || { echo "validate-config has no '== ${SECTION} ==' section"; false; }
  ! section_lines "${BATS_TEST_TMPDIR}/vc-before.txt" | grep -q '^FAIL' || { section_lines "${BATS_TEST_TMPDIR}/vc-before.txt"; false; }

  # (b) mutate: drop every jq-neutral line from the hooks
  for f in "$s"/home/hooks/*.sh; do
    case "$f" in */jq-neutral.sh) continue ;; esac
    grep -v 'jq-neutral' "$f" >"$f.new" || true
    cat "$f.new" >"$f"; rm -f "$f.new"
  done
  ! grep -rq 'jq-neutral' "$s"/home/hooks --include='*.sh' --exclude='jq-neutral.sh' || { echo "mutation left a source line"; false; }

  # the behavioural check goes red: the poisoned HOME now changes the gate's answer
  as_home "$BAD_HOME" "$r" "$in" "$s/home/hooks/gate-tracked-edit.sh"
  local bad_rc="$RC" bad_out="$OUT"
  { [ "$bad_rc" -ne "$CLEAN_RC" ] || [ "$bad_out" != "$CLEAN_OUT" ]; } || { echo "mutated hook still answered alike under a poisoned HOME"; false; }

  # and the validate-config section goes red
  as_home "$CLEAN_HOME" "$s" /dev/null bash scripts/validate-config.sh
  printf '%s\n' "$OUT" >"${BATS_TEST_TMPDIR}/vc-after.txt"
  [ "$RC" -ne 0 ] || { echo "validate-config passed on the mutated tree"; false; }
  section_lines "${BATS_TEST_TMPDIR}/vc-after.txt" | grep -q '^FAIL' || { echo "no FAIL in the '${SECTION}' section"; false; }
}
