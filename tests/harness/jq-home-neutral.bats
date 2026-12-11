#!/usr/bin/env bats
# AB#1054 — every harness jq call runs without the user's ~/.jq.
#
# jq loads $HOME/.jq into every program it compiles, and a definition there
# replaces a builtin. The harness's hooks and scripts call jq as a bare command,
# so a ~/.jq could change a gate's verdict. The fix is one neutral `jq` shell
# function (home/hooks/jq-neutral.sh) that runs `HOME=/dev/null command jq`, sourced
# by every jq-using shell file, and a validate-config section that holds that.
#
# Actor: the Operator, whose ~/.jq is hostile (or just broken); task: run the
# harness's gates; question: does each answer exactly as under a clean HOME?
#
# Every subject is run under a clean HOME and under a HOME whose .jq is a syntax
# error (an un-neutralised jq exits 3 there). The test's own jq calls never see
# the poisoned HOME: only the subject's environment carries it.
# DEFERRED: AB#1091 (CR-5, CR-6, R10, R12)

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
  printf '%s\n' 'def select(f): empty;' >"${TRUE_HOME}/.jq"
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
  [ "$(cd "$r" && HOME="$TRUE_HOME" command jq -nc '[1, 2] | map(select(. > 1))')" = "[]" ]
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

# =============================================================================
# Binding pass (AB#1054): the neutral function, its copy, the gate's refused
# shapes, the forge and board ports, the presence checks, and the fallback.
# =============================================================================

NEUTRAL="${REPO_ROOT}/home/hooks/jq-neutral.sh"

# scratch_tree <dir> — a git archive of HEAD as a git repo of its own (validate-config
# reads the tree it sits in); never the worktree.
scratch_tree() {
  mkdir -p "$1"
  git -C "$REPO_ROOT" archive HEAD | tar -x -C "$1"
  git -C "$1" init -q
}

# no_jq_path <dir> — a PATH directory holding every tool of /usr/bin and /bin except jq.
no_jq_path() {
  local f b
  mkdir -p "$1"
  for f in /usr/bin/* /bin/*; do
    b="${f##*/}"
    [ "$b" = jq ] || ln -sf "$f" "$1/$b" 2>/dev/null || true
  done
}

# contract_probe <bash> — sources the neutral file, then records what the function
# kept: stdin -> stdout, jq's stderr, jq's exit statuses, the caller's HOME.
contract_probe() {
  local d="${BATS_TEST_TMPDIR:?}/probe"
  rm -rf "$d"
  mkdir -p "$d"
  "$1" -c '
    . "$1"
    printf "%s" "{\"a\":7}" | jq -r ".a" >"$2/out" 2>"$2/err"; echo "rc_ok=$?" >"$2/rc"
    printf "%s" "{" | jq . >/dev/null 2>"$2/err2"; echo "rc_bad=$?" >>"$2/rc"
    jq -n -e "false" >/dev/null 2>&1; echo "rc_false=$?" >>"$2/rc"
    echo "home=$HOME" >>"$2/rc"
    jq -rn "\"x\"" | { read -r l; echo "piped=$l" >>"$2/rc"; }
  ' _ "$NEUTRAL" "$d"
}

check_contract() {
  local sh="$1" h="$2" d="${BATS_TEST_TMPDIR:?}/probe"
  HOME="$h" contract_probe "$sh"
  [ "$(cat "$d/out")" = "7" ] || { echo "stdin->stdout: $(cat "$d/out")"; return 1; }
  grep -qx 'rc_ok=0' "$d/rc" || { cat "$d/rc"; return 1; }
  { grep -q '^rc_bad=' "$d/rc" && ! grep -qx -e 'rc_bad=0' -e 'rc_bad=3' "$d/rc"; } || { cat "$d/rc"; return 1; }
  grep -qx 'rc_false=1' "$d/rc" || { cat "$d/rc"; return 1; }
  grep -qx "home=$h" "$d/rc" || { echo "caller's HOME changed:"; cat "$d/rc"; return 1; }
  grep -qx 'piped=x' "$d/rc" || { cat "$d/rc"; return 1; }
  [ -s "$d/err2" ] || { echo "jq's stderr was not kept"; return 1; }
}

@test "the neutral jq keeps stdin, stdout, stderr and exit status, leaves the caller's HOME, and ignores a poisoned ~/.jq under the PATH bash (supporting, proves no scenario)" {
  check_contract bash "$BAD_HOME"
  check_contract bash "$TRUE_HOME"
  # not vacuous: the bare binary does choke on this HOME
  run env HOME="$BAD_HOME" jq -n 1
  [ "$status" -eq 3 ]
}

@test "the neutral jq keeps stdin, stdout, stderr and exit status, leaves the caller's HOME, and ignores a poisoned ~/.jq under /bin/bash 3.2 (supporting, proves no scenario)" {
  [ -x /bin/bash ] || skip "no /bin/bash on this machine"
  case "$(/bin/bash -c 'echo ${BASH_VERSINFO[0]}')" in 3) ;; *) skip "/bin/bash is not bash 3.x here" ;; esac
  check_contract /bin/bash "$BAD_HOME"
  check_contract /bin/bash "$TRUE_HOME"
}

@test "scripts/forge/jq-neutral.sh is byte-equal to home/hooks/jq-neutral.sh (supporting, proves no scenario)" {
  cmp -s "$REPO_ROOT/scripts/forge/jq-neutral.sh" "$NEUTRAL"
}

# --- a forge script and a board script under a poisoned HOME ----------------------

@test "the forge port answers get_capability --all under a poisoned HOME as under a clean one (supporting, proves no scenario)" {
  printf 'FORGE_PLATFORM=mock\n' >"$BATS_TEST_TMPDIR/forge.env"
  export FORGE_CONFIG="$BATS_TEST_TMPDIR/forge.env" FORGE_PLATFORM=mock
  export FORGE_MOCK_STATE="$BATS_TEST_TMPDIR/forge-state.json"
  same_answer "$BAD_HOME" "$BATS_TEST_TMPDIR" /dev/null bash "$REPO_ROOT/scripts/forge/port.sh" get_capability --all
  [ "$CLEAN_RC" -eq 0 ] || { echo "$CLEAN_OUT"; false; }
  [ "$(jq -r '.strategy_squash' <<<"$CLEAN_OUT")" = "true" ] || { echo "$CLEAN_OUT"; false; }
}

@test "the board port answers create_item and list_items Component on a mock board under a poisoned HOME as under a clean one (supporting, proves no scenario)" {
  printf 'BOARD_PLATFORM=mock\n' >"$BATS_TEST_TMPDIR/board.env"
  export BOARD_CONFIG="$BATS_TEST_TMPDIR/board.env"
  unset BOARD_PLATFORM BOARD_PROFILE BOARD_DRY_RUN
  local comp c_rc c_out
  comp="$(jq -r '.workItemTypes.component' "$REPO_ROOT/scripts/boards/default-process.json")"
  local port="$REPO_ROOT/scripts/boards/port.sh" ops=0
  # each home gets its own fresh board, so the two answers are comparable
  while [ "$ops" -lt 2 ]; do
    ops=$((ops + 1))
    if [ "$ops" -eq 1 ]; then set -- create_item "$comp" probe; else set -- list_items "$comp"; fi
    MOCK_BOARD_STATE="$BATS_TEST_TMPDIR/b-clean.json" as_home "$CLEAN_HOME" "$BATS_TEST_TMPDIR" /dev/null bash "$port" "$@"
    c_rc="$RC"; c_out="$OUT"
    MOCK_BOARD_STATE="$BATS_TEST_TMPDIR/b-bad.json" as_home "$BAD_HOME" "$BATS_TEST_TMPDIR" /dev/null bash "$port" "$@"
    { [ "$RC" -eq "$c_rc" ] && [ "$OUT" = "$c_out" ]; } || { echo "$1: clean($c_rc): $c_out"; echo "poisoned($RC): $OUT"; false; }
    [ "$c_rc" -eq 0 ] || { echo "$1: $c_out"; false; }
  done
  grep -qF "probe" <<<"$c_out" || { echo "$c_out"; false; }
}

# --- the presence checks (type -P) ---------------------------------------------

@test "record.sh reports jq missing when no jq binary is on PATH, though the neutral jq function is sourced (supporting, proves no scenario)" {
  local d="${BATS_TEST_TMPDIR}/nojq"
  no_jq_path "$d"
  [ ! -e "$d/jq" ]
  run env PATH="$d" bash "$RECORD_SH" validate --file /dev/null
  [ "$status" -eq 1 ] || { echo "status $status: $output"; false; }
  grep -qF "jq is not on PATH" <<<"$output" || { echo "$output"; false; }
}

@test "validate-config.sh's Prerequisites check reports jq missing when no jq binary is on PATH, though the neutral jq function is sourced (supporting, proves no scenario)" {
  local d="${BATS_TEST_TMPDIR}/nojq"
  no_jq_path "$d"
  # the first lines only: the rest of a run without jq is not the subject
  run env PATH="$d" bash -c 'cd "$1" && bash scripts/validate-config.sh 2>&1 | head -3' _ "$REPO_ROOT"
  grep -qF "FAIL: jq is not on PATH" <<<"$output" || { echo "$output"; false; }
}

# --- the validate-config section over a fixture tree ------------------------------

# fx <name> — stdin becomes scripts/<name> in the scratch tree $FXT.
fx() { cat >"$FXT/scripts/$1"; }

# @verifies REQ-481
@test "REQ-481: the jq HOME-neutral section rejects each bypass class and a differing copy with a reason, and passes a decoy" {
  FXT="${BATS_TEST_TMPDIR}/fxt"
  scratch_tree "$FXT"
  local src='[ ! -f "$(dirname -- "${BASH_SOURCE[0]}")/../home/hooks/jq-neutral.sh" ] || . "$(dirname -- "${BASH_SOURCE[0]}")/../home/hooks/jq-neutral.sh"'
  printf '#!/usr/bin/env bash\n%s\ncommand jq -n 1\n' "$src" | fx zzfx-command.sh
  printf '#!/usr/bin/env bash\n%s\nexec jq -n 1\n' "$src" | fx zzfx-exec.sh
  printf '#!/usr/bin/env bash\n%s\n/usr/bin/jq -n 1\n' "$src" | fx zzfx-path.sh
  printf '#!/usr/bin/env bash\n%s\nenv jq -n 1\n' "$src" | fx zzfx-env.sh
  printf "#!/usr/bin/env bash\n%s\nbash -c 'jq -n 1'\n" "$src" | fx zzfx-bashc.sh
  printf '#!/usr/bin/env bash\njq -n 1\n%s\n' "$src" | fx zzfx-late.sh
  printf '#!/usr/bin/env bash\nf() {\n  %s\n}\nf\njq -n 1\n' "$src" | fx zzfx-fnsource.sh
  # round 2: an arithmetic shift, time's option, a launcher not on any list, an
  # unterminated here-document, a lib.sh reached by climbing out of the directory
  printf '#!/usr/bin/env bash\n%s\n(( x << y ))\ncommand jq -n 1\n' "$src" | fx zzfx-shift.sh
  printf '#!/usr/bin/env bash\n%s\ntime -p command jq -n 1\n' "$src" | fx zzfx-time.sh
  printf '#!/usr/bin/env bash\n%s\narch -arm64 jq -n 1\n' "$src" | fx zzfx-arch.sh
  printf '#!/usr/bin/env bash\n%s\ncat <<EOF\nnever closed\n' "$src" | fx zzfx-heredoc.sh
  printf '#!/usr/bin/env bash\n. "$(dirname -- "${BASH_SOURCE[0]}")/../feedback/lib.sh"\njq -n 1\n' | fx forge/zzfx-climb.sh
  # the original holds more than the one definition (the forge copy differs below anyway)
  printf 'jq() { command jq "$@"; }\n' >>"$FXT/home/hooks/jq-neutral.sh"
  # the decoy: jq only in comments, strings and quoted here-documents, properly sourced
  {
    printf '#!/usr/bin/env bash\n# command jq, exec jq, env jq and bash -c jq in a comment\n%s\n' "$src"
    printf "msg='exec jq and env jq are refused'\n"
    printf 'cat <<'"'"'EOF'"'"'\n  command jq -n 1\n  bash -c "jq -n 1"\nEOF\n'
    printf 'echo "$msg" | jq -R .\n'
  } | fx zzfx-decoy.sh
  # a copy that differs from the original
  printf '%s\n' 'jq() { command jq "$@"; }' >"$FXT/scripts/forge/jq-neutral.sh"
  git -C "$FXT" add -A
  git -C "$FXT" -c user.email=t@example.com -c user.name=T -c commit.gpgsign=false commit -q -m scratch

  as_home "$CLEAN_HOME" "$FXT" /dev/null bash scripts/validate-config.sh
  printf '%s\n' "$OUT" >"${BATS_TEST_TMPDIR}/vc-fx.txt"
  local sec
  sec="$(section_lines "${BATS_TEST_TMPDIR}/vc-fx.txt")"
  [ -n "$sec" ] || { echo "no '== ${SECTION} ==' section"; false; }
  local want
  for want in 'zzfx-command.sh:3: [command]' 'zzfx-exec.sh:3: [exec]' 'zzfx-path.sh:3: [path]' \
              'zzfx-env.sh:3: [launcher]' 'zzfx-bashc.sh:3: [shell]' 'zzfx-late.sh:2: [late-source]' \
              'zzfx-fnsource.sh:6: [no-source]' 'scripts/forge/jq-neutral.sh is not byte-equal' \
              'zzfx-shift.sh:4: [command]' 'zzfx-time.sh:3: [command]' 'zzfx-arch.sh:3: [launcher]' \
              'zzfx-heredoc.sh:4: [lexer]' 'zzfx-climb.sh:2: [lib]' 'must hold exactly one line'; do
    grep -F "FAIL: " <<<"$sec" | grep -qF -- "$want" || { echo "no FAIL for '$want' in the section:"; echo "$sec"; false; }
  done
  # the decoy is never named in a FAIL line
  ! grep -F "FAIL: " <<<"$sec" | grep -qF 'zzfx-decoy.sh' || { echo "$sec"; false; }
}

# --- the fallback ----------------------------------------------------------------

@test "with jq-neutral.sh missing, the hooks and the forge port define the neutral jq inline, and a poisoned ~/.jq changes none of their answers" {
  local s="${BATS_TEST_TMPDIR}/fallback" r="${BATS_TEST_TMPDIR}/gated" in
  scratch_tree "$s"
  rm -f "$s/home/hooks/jq-neutral.sh" "$s/scripts/forge/jq-neutral.sh"
  mk_gated "$r"
  in="$(edit_input "$r")"
  same_answer "$BAD_HOME" "$r" "$in" "$s/home/hooks/gate-tracked-edit.sh"
  [ "$CLEAN_RC" -eq 2 ] || { echo "clean exit $CLEAN_RC: $CLEAN_OUT"; false; }
  local gate_rc="$CLEAN_RC" gate_out="$CLEAN_OUT"
  printf 'FORGE_PLATFORM=mock\n' >"$BATS_TEST_TMPDIR/forge.env"
  export FORGE_CONFIG="$BATS_TEST_TMPDIR/forge.env" FORGE_PLATFORM=mock FORGE_MOCK_STATE="$BATS_TEST_TMPDIR/forge-state.json"
  same_answer "$BAD_HOME" "$BATS_TEST_TMPDIR" /dev/null bash "$s/scripts/forge/port.sh" get_capability --all
  [ "$CLEAN_RC" -eq 0 ] || { echo "$CLEAN_OUT"; false; }
  # not vacuous: without the inline definition the same hook does answer differently
  awk '/^\[ -f "\$_hook_lib_dir\/jq-neutral.sh" \] \|\| \{$/{skip=1} !skip{print} skip&&/^\}$/{skip=0}' "$s/home/hooks/lib.sh" >"$s/lib.new"
  ! cmp -s "$s/lib.new" "$s/home/hooks/lib.sh" || { echo "the inline fallback block was not found in lib.sh"; false; }
  cat "$s/lib.new" >"$s/home/hooks/lib.sh"
  as_home "$BAD_HOME" "$r" "$in" "$s/home/hooks/gate-tracked-edit.sh"
  { [ "$RC" -ne "$gate_rc" ] || [ "$OUT" != "$gate_out" ]; } || { echo "the gate answered alike without the fallback: $OUT"; false; }
}

@test "a script that sources jq-neutral.sh itself has no fallback: with the file missing it runs on the bare jq, and a poisoned ~/.jq changes its answer (the documented residual)" {
  local s="${BATS_TEST_TMPDIR}/residual"
  scratch_tree "$s"
  rm -f "$s/home/hooks/jq-neutral.sh"
  printf '{"governance":"governed","protected":["src/**"]}\n' >"$BATS_TEST_TMPDIR/gate.json"
  as_home "$CLEAN_HOME" "$BATS_TEST_TMPDIR" /dev/null bash "$s/scripts/governance-profile.sh" --gate-file "$BATS_TEST_TMPDIR/gate.json"
  [ "$RC" -eq 0 ] || { echo "rc=$RC: $OUT"; false; }
  [ "$(jq -r '.profile' <<<"$OUT")" = "governed" ] || { echo "$OUT"; false; }
  as_home "$BAD_HOME" "$BATS_TEST_TMPDIR" /dev/null bash "$s/scripts/governance-profile.sh" --gate-file "$BATS_TEST_TMPDIR/gate.json"
  [ "$RC" -ne 0 ] || { echo "the missing-file case was neutral anyway: $OUT"; false; }
}

# =============================================================================
# Fix round 2 (AB#1054): a jq that does not RUN with HOME=/dev/null is not a jq.
# =============================================================================

# mk_shim_jq — a jq the way a version manager (asdf, mise) installs it: a shim
# first on PATH that finds the real binary through $HOME. Under the neutral jq's
# HOME=/dev/null it cannot, and exits non-zero on every call. Sets SHIM_HOME (the
# HOME it works under) and SHIM_PATH (a PATH with the shim first).
mk_shim_jq() {
  local real
  real="$(type -P jq)"
  SHIM_HOME="${BATS_TEST_TMPDIR}/shim-home"
  mkdir -p "$SHIM_HOME/.fakevm" "${BATS_TEST_TMPDIR}/shim-bin"
  ln -sf "$real" "$SHIM_HOME/.fakevm/jq"
  printf '#!/bin/sh\nexec "$HOME/.fakevm/jq" "$@"\n' >"${BATS_TEST_TMPDIR}/shim-bin/jq"
  chmod +x "${BATS_TEST_TMPDIR}/shim-bin/jq"
  SHIM_PATH="${BATS_TEST_TMPDIR}/shim-bin:$PATH"
  # the premise: the shim works under its HOME and fails under HOME=/dev/null
  [ "$(HOME="$SHIM_HOME" PATH="$SHIM_PATH" jq -n 1)" = "1" ]
  ! HOME=/dev/null PATH="$SHIM_PATH" jq -n 1 >/dev/null 2>&1
}

# @verifies REQ-384
@test "REQ-384: with a jq that needs \$HOME to find its binary, the edit gate takes the no-jq path and denies a protected edit instead of allowing it silently" {
  mk_shim_jq
  local r="${BATS_TEST_TMPDIR}/gated" in
  mk_gated "$r"
  in="$(edit_input "$r")"
  as_home "$SHIM_HOME" "$r" "$in" env PATH="$SHIM_PATH" "$HOOKS/gate-tracked-edit.sh"
  [ "$RC" -eq 2 ] || { echo "exit $RC (a silent allow is 0): $OUT"; false; }
  grep -qF "BLOCKED" <<<"$OUT" || { echo "$OUT"; false; }
  grep -qF "does not run with HOME=/dev/null" <<<"$OUT" || { echo "the cause is not named: $OUT"; false; }
}

# @verifies REQ-384
@test "REQ-384: with a jq that needs \$HOME to find its binary, the default-branch guard warns that it is INERT and records a fault instead of exiting silently" {
  mk_shim_jq
  local r="${BATS_TEST_TMPDIR}/trunkrepo"
  mk_trunk "$r"
  printf '{"tool_name":"Bash","tool_input":{"command":"git commit -m wip"}}' >"${BATS_TEST_TMPDIR}/guard.json"
  as_home "$SHIM_HOME" "$r" "${BATS_TEST_TMPDIR}/guard.json" env PATH="$SHIM_PATH" "$HOOKS/guard-default-branch.sh"
  grep -qF "INERT" <<<"$OUT" || { echo "no INERT warning (rc=$RC): $OUT"; false; }
  grep -qF "does not run with HOME=/dev/null" <<<"$OUT" || { echo "the cause is not named: $OUT"; false; }
  grep -qF '"event":"fault"' "$SHIM_HOME/.claude/gate-log.jsonl" || { echo "no fault recorded"; false; }
}

@test "session-context.sh says the gates are INERT when jq does not run with HOME=/dev/null (supporting, proves no scenario)" {
  mk_shim_jq
  local r="${BATS_TEST_TMPDIR}/gated"
  mk_gated "$r"
  printf '{"cwd":"%s"}' "$r" >"${BATS_TEST_TMPDIR}/sc.json"
  as_home "$SHIM_HOME" "$r" "${BATS_TEST_TMPDIR}/sc.json" env PATH="$SHIM_PATH" "$HOOKS/session-context.sh"
  grep -qF "INERT" <<<"$OUT" || { echo "$OUT"; false; }
}

@test "install.sh --check fails and names the cause when the jq on PATH does not run with HOME=/dev/null (supporting, proves no scenario)" {
  mk_shim_jq
  as_home "$SHIM_HOME" "$BATS_TEST_TMPDIR" /dev/null env PATH="$SHIM_PATH" bash "$REPO_ROOT/scripts/install.sh" --check
  grep -F "does not run with HOME=/dev/null" <<<"$OUT" | grep -qF "jq" || { echo "$OUT"; false; }
  ! grep -qF "jq is available" <<<"$OUT" || { echo "--check said jq is available: $OUT"; false; }
}

@test "validate-config.sh's Prerequisites check fails and names the cause when the jq on PATH does not run with HOME=/dev/null (supporting, proves no scenario)" {
  mk_shim_jq
  run env HOME="$SHIM_HOME" PATH="$SHIM_PATH" bash -c 'cd "$1" && bash scripts/validate-config.sh 2>&1 | head -3' _ "$REPO_ROOT"
  grep -F "FAIL: " <<<"$output" | grep -qF "does not run with HOME=/dev/null" || { echo "$output"; false; }
}

@test "consent.sh's _hf_jq leaves the caller's HOME alone under bash's POSIX mode, where a prefix assignment on a function call persists (supporting, proves no scenario)" {
  local def
  def="$(grep -E '^_hf_jq\(\)' "$REPO_ROOT/home/skills/harness-feedback/consent.sh")"
  [ -n "$def" ] || { echo "no _hf_jq definition found"; false; }
  # no HOME= prefix in front of the jq it runs: it would not be jq's HOME (the
  # neutral function sets that), and in POSIX mode a prefix on a call can persist
  ! grep -qE 'HOME=' <<<"$def" || { echo "_hf_jq still sets HOME: $def"; false; }
  run env HOME="$CLEAN_HOME" SHELLOPTS=posix bash -c '
    . "$1"
    eval "$2"
    _hf_jq -n 1 >/dev/null
    printf "%s" "$HOME"
  ' _ "$NEUTRAL" "$def"
  [ "$output" = "$CLEAN_HOME" ] || { echo "HOME after _hf_jq: $output"; false; }
}

@test "hook_require_jq still reports a missing jq when a function named jq exists and the PATH holds none, and records the fault under the test's HOME (supporting, proves no scenario)" {
  # the round-1 guarantee, kept: `type -P` AND runs
  local nojq="${BATS_TEST_TMPDIR}/nojq-bin"
  no_jq_path "$nojq"
  run env HOME="${BATS_TEST_TMPDIR}/h-empty" bash -c '
    jq() { :; }
    source "$1/lib.sh"
    PATH="$2"
    hook_require_jq probe-hook
  ' _ "$HOOKS" "$nojq"
  [ "$status" -ne 0 ]
  grep -qF "jq is not on PATH" <<<"$output" || { echo "$output"; false; }
  grep -qF '"hook":"probe-hook"' "${BATS_TEST_TMPDIR}/h-empty/.claude/gate-log.jsonl" || { echo "fault not recorded under the test's HOME"; false; }
}
