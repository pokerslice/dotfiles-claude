#!/usr/bin/env bats
#
# Review round 3: the edit gate's answer is read strictly, .claude is a
# plain directory, committed names are exact, the lock break has one winner.
#
# One of the tests/requirements/req-1034-*.bats files (AB#1099 split the one
# req-1034.bats by area so the bar's --jobs pool runs them in parallel). The
# setup, the target-repository helpers and every helper more than one file uses
# are in tests/lib/req-1034.bash.

load '../lib/req-1034'

# ---------------------------------------------------------------------------
# Review round 3: the edit gate's answer is read strictly; .claude is a plain
# directory of the repository, now and at HEAD; committed names are exact; the
# character set does not depend on jq's Unicode tables; the lock break has one
# winner; the skill says where the marker's id comes from.
# ---------------------------------------------------------------------------

# broken_gate — the fixture's edit gate with a syntax error on its second line:
# bash exits 2 on it, the same status as a deny.
broken_gate() {
  local g="$FX/home/hooks/gate-tracked-edit.sh"
  { sed -n '1p' "$g"; printf 'fi\n'; sed '1d' "$g"; } >"$g.broken"
  mv "$g.broken" "$g"
}

@test "hardening (supporting, proves no scenario): an edit gate that exits 2 without its BLOCKED: line has crashed, not refused — protects does not report protection, check and set-rung cannot ask it" {
  obr_fixture
  broken_gate
  run bash "$FX/home/hooks/gate-tracked-edit.sh" </dev/null
  [ "$status" -eq 2 ]
  ! grep -q '^BLOCKED:' <<<"$output" || false
  local fx_rec="$FX/scripts/onboard/record.sh"
  run bash "$fx_rec" protects --gate-file "$TEMPLATE"
  [ "$status" -eq 1 ]
  grep -q 'without its BLOCKED: line' <<<"$output"
  grep -q 'cannot judge' <<<"$output"
  mk_target
  declare_posture adopting
  commit_all
  mark
  run bash "$fx_rec" check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'without its BLOCKED: line' <<<"$output"
  run bash "$fx_rec" set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'without its BLOCKED: line' <<<"$output"
  grep -q 'whether the record may be written is unknown' <<<"$output"
  [ ! -e "$(rec_file)" ]
  # The template check of validate-config.sh fails with it.
  obr_run
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
    && grep -q "^FAIL: record.sh protects does not confirm" <<<"$output" \
    || { echo "$output" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): a gate.json the edit gate cannot parse is no allowance — the gate fails open on it, so check and set-rung refuse" {
  mk_target
  put_gate '{"protected":"x"}'
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'allows every write it cannot parse' <<<"$output"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'allows every write it cannot parse' <<<"$output"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): check's dry run sees the user's global git configuration — where only safe.directory lets git in, check refuses what set-rung refuses" {
  mk_target
  declare_posture adopting
  commit_all
  # git's ownership check, forced: the repository reads as another user's, and
  # only the global safe.directory lets git into it.
  unset GIT_CONFIG_GLOBAL
  printf '[safe]\n\tdirectory = *\n' >"$HOME/.gitconfig"
  export GIT_TEST_ASSUME_DIFFERENT_OWNER=1
  if HOME="${BATS_TEST_TMPDIR}/nohome" git -C "$TARGET" rev-parse --show-toplevel >/dev/null 2>&1; then
    skip "this git does not honour GIT_TEST_ASSUME_DIFFERENT_OWNER — the ownership divergence cannot be staged"
  fi
  git -C "$TARGET" rev-parse --show-toplevel >/dev/null
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'set-rung would be refused' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -q 'refused by the edit gate' <<<"$output"
  [ ! -e "$(rec_file)" ]
  mark
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 0 ]
  choose adopting
  [ "$status" -eq 0 ]
  rung_is adopting
}

@test "hardening (supporting, proves no scenario): a .claude that is a repository of its own — planted git init, or a .git file — is refused; the edit gate would look for its gate.json inside it" {
  committed_governed
  declare_posture regulated
  local before; before="$(cksum <"$(rec_file)")"
  git init -q "$TARGET/.claude"
  local c
  for c in check set-rung; do
    rec "$c" --repo "$TARGET" --rung regulated
    [ "$status" -eq 1 ] || { echo "$c: exit $status: $output" >&2; return 1; }
    grep -q 'holds a .git of its own' <<<"$output"
  done
  [ "$(cksum <"$(rec_file)")" = "$before" ]
  rm -rf "$TARGET/.claude/.git"
  printf 'gitdir: %s\n' "${BATS_TEST_TMPDIR}/elsewhere.git" >"$TARGET/.claude/.git"
  rec set-rung --repo "$TARGET" --rung regulated
  [ "$status" -eq 1 ]
  grep -q 'holds a .git of its own' <<<"$output"
  [ "$(cksum <"$(rec_file)")" = "$before" ]
}

@test "hardening (supporting, proves no scenario): a .claude committed as a submodule (a gitlink) at HEAD is refused, never skipped — the floor is not judged without it" {
  mk_target
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -q --allow-empty -m init
  git -C "$TARGET" update-index --add --cacheinfo "160000,$(git -C "$TARGET" rev-parse HEAD),.claude"
  git -C "$TARGET" -c user.email=o@example.invalid -c commit.gpgsign=false commit -qm submodule
  [ "$(git -C "$TARGET" ls-tree HEAD .claude | cut -d' ' -f1)" = "160000" ]
  # The work tree's .claude is a plain directory declaring a lower rung that
  # does not protect the record.
  put_gate '{"governance":"adopting","protected":[".claude/gate.json"]}'
  rec check --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  grep -qF 'the committed .claude (HEAD) is not a directory (mode 160000)' <<<"$output"
  rec set-rung --repo "$TARGET" --rung adopting
  [ "$status" -eq 1 ]
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): committed names are matched exactly but for ASCII case — non-ASCII files at the root or in .claude are not a record or a gate.json" {
  mk_target
  mkdir -p "$TARGET/文档" "$TARGET/.claude"
  printf '{}' >"$TARGET/文档/配置.json"
  printf '{}' >"$TARGET/.claude/設定.json"
  commit_all
  rec check --repo "$TARGET" --rung ungated
  [ "$status" -eq 0 ]
  choose ungated
  [ "$status" -eq 0 ]
  rung_is ungated
}

@test "hardening (supporting, proves no scenario): a chosen_by with an emoji's variation selector, or a character newer than this jq's Unicode tables, is a valid record; a name chosen now is recorded without the selector" {
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"Ola ❤️","chosen_at":"2026-01-02T03:04:05Z"}}' >"${BATS_TEST_TMPDIR}/vs.json"
  printf '%s' '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"Ola 🫨","chosen_at":"2026-01-02T03:04:05Z"}}' >"${BATS_TEST_TMPDIR}/new.json"
  rec validate --file "${BATS_TEST_TMPDIR}/vs.json" --file "${BATS_TEST_TMPDIR}/new.json"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ -z "$output" ]
  mk_target "$(printf 'Ola \342\235\244\357\270\217')"
  choose ungated
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.chosen_by' "$(rec_file)")" = "$(printf 'Ola \342\235\244')" ]
}

@test "hardening (supporting, proves no scenario): a chosen_by of variation selectors only is blank; a noncharacter or a private-use character is refused" {
  bad_record vsonly '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"️ ︎","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
  bad_record nonchar '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"a﷐b","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
  bad_record privuse '{"schema":"onboarding/v1","harness_release":"v1","legacy":[],"governance":{"rung":"adopting","chosen_by":"ab","chosen_at":"2026-01-02T03:04:05Z"}}' 'chosen_by'
  TARGET="${BATS_TEST_TMPDIR}/t-vs"
  mk_target "$(printf '\357\270\217 \357\270\216')"
  rec set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 1 ]
  grep -q 'no git user.name' <<<"$output"
  [ ! -e "$(rec_file)" ]
}

@test "hardening (supporting, proves no scenario): an empty lock directory older than a moment is a holder killed before it wrote its PID — broken, and the record written" {
  mk_target
  local lk="$TARGET/.claude/.onboarding.json.lock"
  mkdir -p "$lk"
  touch -t 200001010000 "$lk"
  ONBOARD_RECORD_LOCK_TRIES=3 choose ungated
  [ "$status" -eq 0 ]
  grep -q 'broke a stale lock' <<<"$output"
  rung_is ungated
  [ "$(ls -A "$TARGET/.claude")" = "onboarding.json" ]
}

@test "hardening (supporting, proves no scenario): several waiters on a dead holder's lock — exactly one breaks it, and no lock or moved-aside lock is left" {
  mk_target
  local lk="$TARGET/.claude/.onboarding.json.lock" dead i n pids=()
  mkdir -p "$lk"
  sh -c 'exit 0' &
  dead=$!
  wait "$dead" || true
  printf '%s\n' "$dead" >"$lk/pid"
  for i in 1 2 3 4 5 6; do
    bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated >"${BATS_TEST_TMPDIR}/w$i.out" 2>&1 &
    pids+=("$!")
  done
  for i in "${!pids[@]}"; do
    wait "${pids[$i]}" || true
  done
  n="$(cat "${BATS_TEST_TMPDIR}"/w*.out | grep -c 'broke a stale lock' || true)"
  [ "$n" -eq 1 ] || { cat "${BATS_TEST_TMPDIR}"/w*.out >&2; return 1; }
  rec validate --repo "$TARGET"
  [ "$status" -eq 0 ]
  [ "$(jq -r '.governance.rung' "$(rec_file)")" = ungated ]
  [ "$(ls -A "$TARGET/.claude")" = "onboarding.json" ] \
    || { ls -lA "$TARGET/.claude" >&2; cat "${BATS_TEST_TMPDIR}"/w*.out >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): the skill says where the onboarding work item's id comes from before the marker is written — step 3's mode, settled first" {
  sentence '\*\*Where that id comes from:\*\* the onboarding.s own work item, in the tracking mode step 3 declares\. So for any rung but `ungated`, settle step 3.s mode question with the Operator first, before `check`'
  sentence 'the onboarding.s entry in `docs/exec-plan\.md`, seeded now from `templates/exec-plan\.md`'
  sentence 'In `board` mode the id is the board item that tracks this onboarding'
  sentence 'If the Operator has no durable id to give, STOP: a gated rung is not declared without one'
  # Step 3 does not ask a second time.
  awk '/^## 3\. /{f=1} f&&/^## 4\. /{exit} f' "$SKILL" | tr '\n' ' ' | tr -s ' ' \
    | grep -qF 'If step 2 declared a gated rung, the mode was settled there, before the marker was written'
}

@test "hardening (supporting, proves no scenario): a commit at HEAD is not called a review — the floor follows what is committed" {
  ! cat "$RECORD_SH" "$SKILL" "$DOCS" | tr '\n#' '  ' | tr -s ' ' | grep -qE 'until a reviewed change commits|That commit is a reviewed change' || false
  grep -q 'The floor follows' "$RECORD_SH"
  sentence 'The floor follows what is committed at HEAD, not what was reviewed'
  tr '\n' ' ' <"$DOCS" | tr -s ' ' | grep -q 'The floor follows what is committed'
}

# ---------------------------------------------------------------------------
# AB#1083: onboarding runs that meet a dead run's lock at the same time.
#
# The order of the runs is staged, not raced: each run gets its own `mv` or
# `date` first on PATH (and `perl`, for a run that gives a moved lock back),
# which stops it at one step until the test lets it go. A run that never reaches
# its step simply runs to its end, so what is asserted is what the Operator
# observes once every run is over, and that the late run was met where it was
# about to give the lock back.
# ---------------------------------------------------------------------------

# stop_at DIR NAME — shim text: the first call to get here leaves DIR/NAME and
# waits (a minute at most) for DIR/NAME.go.
stop_at() {
  printf '[ -e "%s/%s" ] || { : >"%s/%s"; i=0; while [ ! -e "%s/%s.go" ] && [ "$i" -lt 600 ]; do sleep 0.1; i=$((i+1)); done; }' \
    "$1" "$2" "$1" "$2" "$1" "$2"
}

# shim_late DIR — DIR/bin/mv, for the run that is slow to break the lock: it
# stops before it moves the lock aside, and before it moves it back.
shim_late() {
  mkdir -p "$1/bin"
  {
    printf '#!/bin/sh\n'
    printf 'from=; to=; for a in "$@"; do from=$to; to=$a; done\n'
    printf 'case "$from" in\n'
    printf '*/.onboarding.json.lock) case "$to" in */.onboarding.json.lock.stale.*) %s ;; esac ;;\n' "$(stop_at "$1" at_break)"
    printf '*/.onboarding.json.lock.stale.*) case "$to" in */.onboarding.json.lock) %s ;; esac ;;\n' "$(stop_at "$1" at_back)"
    printf 'esac\n'
    printf 'exec "%s" "$@"\n' "$(command -v mv)"
  } >"$1/bin/mv"
  chmod +x "$1/bin/mv"
}

# shim_holder DIR — DIR/bin/date, for a run that is still at work while it holds
# the lock: it stops at its first UTC timestamp.
shim_holder() {
  mkdir -p "$1/bin"
  {
    printf '#!/bin/sh\n'
    printf 'case "$1" in -u) %s ;; esac\n' "$(stop_at "$1" holds)"
    printf 'exec "%s" "$@"\n' "$(command -v date)"
  } >"$1/bin/date"
  chmod +x "$1/bin/date"
}

# start_run DIR — `set-rung ungated` in the background with DIR/bin first on
# PATH; its output in DIR/out; its PID in RUN_PID.
start_run() {
  PATH="$1/bin:$PATH" bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated >"$1/out" 2>&1 </dev/null 3>&- &
  RUN_PID=$!
}

# reached FILE PID — wait until the run has left FILE or has ended.
reached() {
  local i=0
  while [ ! -e "$1" ] && kill -0 "$2" 2>/dev/null && [ "$i" -lt 200 ]; do sleep 0.1; i=$((i+1)); done
}

# @verifies REQ-1034
@test "REQ-1034: The Operator's choice becomes the declared rung and is recorded - after several onboarding runs met a dead run's lock at once" {
  spec_log_needed
  mk_target
  local lk="$TARGET/.claude/.onboarding.json.lock" dead
  local late="${BATS_TEST_TMPDIR}/late" first="${BATS_TEST_TMPDIR}/first" second="${BATS_TEST_TMPDIR}/second"
  local late_pid first_pid second_pid r met_at_back=no
  mkdir -p "$lk"
  sh -c 'exit 0' &
  dead=$!
  wait "$dead" || true
  printf '%s\n' "$dead" >"$lk/pid"
  shim_late "$late"
  shim_back "$late"
  shim_holder "$first"
  shim_holder "$second"

  # One run finds the dead lock and is about to break it ...
  start_run "$late"; late_pid=$RUN_PID
  reached "$late/at_break" "$late_pid"
  # ... another breaks it first, takes the lock and is at work under it ...
  start_run "$first"; first_pid=$RUN_PID
  reached "$first/holds" "$first_pid"
  # ... the late one goes on, and is about to give the lock back ...
  : >"$late/at_break.go"
  reached "$late/at_back" "$late_pid"
  [ ! -e "$late/at_back" ] || met_at_back=yes
  # ... a third takes the lock meanwhile; then every run goes on to its end.
  start_run "$second"; second_pid=$RUN_PID
  reached "$second/holds" "$second_pid"
  : >"$late/at_back.go"
  # No run writes "ended": these two waits are for the run itself to end.
  reached "$late/ended" "$late_pid"
  : >"$first/holds.go"
  reached "$first/ended" "$first_pid"
  : >"$second/holds.go"
  wait "$late_pid" || true
  wait "$first_pid" || true
  wait "$second_pid" || true

  # No onboarding is running now. The next one declares a rung and records it.
  declare_posture adopting
  mark
  ONBOARD_RECORD_LOCK_TRIES=3 choose adopting
  [ "$status" -eq 0 ] || {
    echo "next onboarding: exit $status: $output" >&2
    for r in "$late" "$first" "$second"; do echo "${r##*/}: $(cat "$r/out")" >&2; done
    ls -AR "$TARGET/.claude" >&2
    return 1
  }
  rung_is adopting
  [ "$(posture_of .profile)" = '"adopting"' ]
  [ -z "$(find "$TARGET/.claude" -name '.onboarding.json*')" ] \
    || { ls -AR "$TARGET/.claude" >&2; return 1; }
  # The order above was the order that ran.
  [ "$met_at_back" = yes ] || { echo "the late run never stopped to give the lock back" >&2; return 1; }
}

# The same meeting of runs, path by path (CR-32, R38). The late run's put-back
# is a rename(2) through perl, so it is stopped at `perl` as well as at the `mv`
# shim_late stops at: a put-back made either way is met at the same point.

# shim_back DIR [EXIT] — DIR/bin/perl stops the run before it gives a moved lock
# back; then the real perl does it, or, with EXIT, perl does nothing and exits so.
shim_back() {
  {
    printf '#!/bin/sh\n'
    printf 'case "$*" in *.onboarding.json.lock.stale.*) %s ;; esac\n' "$(stop_at "$1" at_back)"
    if [ -n "${2-}" ]; then printf 'exit %s\n' "$2"; else printf 'exec "%s" "$@"\n' "$(command -v perl)"; fi
  } >"$1/bin/perl"
  chmod +x "$1/bin/perl"
}

# dead_lock — a lock at $lk left by a process that is gone; its PID in DEAD.
dead_lock() {
  lk="$TARGET/.claude/.onboarding.json.lock"
  mkdir -p "$lk"
  sh -c 'exit 0' &
  DEAD=$!
  wait "$DEAD" || true
  printf '%s\n' "$DEAD" >"$lk/pid"
}

# late_holds_aside [EXIT] — a late run has moved the live lock of a first run,
# which is at work under it, aside, and is about to give it back (shim_back).
late_holds_aside() {
  late="${BATS_TEST_TMPDIR}/late" first="${BATS_TEST_TMPDIR}/first"
  dead_lock
  shim_late "$late"
  shim_back "$late" "${1-}"
  shim_holder "$first"
  ONBOARD_RECORD_LOCK_TRIES=3 start_run "$late"; late_pid=$RUN_PID
  reached "$late/at_break" "$late_pid"
  start_run "$first"; first_pid=$RUN_PID
  reached "$first/holds" "$first_pid"
  : >"$late/at_break.go"
  reached "$late/at_back" "$late_pid"
  [ -e "$late/at_back" ] && [ ! -e "$lk" ]
}

# no_strays — .claude holds no lock, moved-aside lock or temporary record.
no_strays() {
  [ -z "$(find "$TARGET/.claude" -name '.onboarding.json*')" ] || { ls -AR "$TARGET/.claude" >&2; return 1; }
}

@test "hardening (supporting, proves no scenario): CR-32 a moved lock whose name a third run has taken is removed, never put inside the third run's lock" {
  spec_log_needed
  mk_target
  local lk DEAD late first late_pid first_pid second_pid st=0
  local second="${BATS_TEST_TMPDIR}/second"
  late_holds_aside
  shim_holder "$second"
  start_run "$second"; second_pid=$RUN_PID
  reached "$second/holds" "$second_pid"
  : >"$late/at_back.go"
  wait "$late_pid" || true
  [ "$(ls -A "$lk")" = pid ] || { ls -AR "$lk" >&2; return 1; }
  [ "$(cat "$lk/pid")" = "$second_pid" ]
  [ -z "$(find "$TARGET/.claude" -name '*.stale.*')" ]
  # The first run lost its lock: it says so and writes nothing.
  : >"$first/holds.go"
  wait "$first_pid" || st=$?
  [ "$st" -eq 1 ]
  grep -q 'was taken over' "$first/out"
  [ ! -e "$(rec_file)" ]
  : >"$second/holds.go"
  wait "$second_pid"
  [ "$(jq -r '.governance.rung' "$(rec_file)")" = ungated ]
  no_strays
}

@test "hardening (supporting, proves no scenario): CR-32 a moved live lock replaces an empty lock directory whose maker has not written its PID, and its holder records" {
  spec_log_needed
  mk_target
  local lk DEAD late first late_pid first_pid
  late_holds_aside
  mkdir "$lk"
  : >"$late/at_back.go"
  wait "$late_pid" || true
  [ "$(ls -A "$lk")" = pid ] || { ls -AR "$lk" >&2; return 1; }
  [ "$(cat "$lk/pid")" = "$first_pid" ]
  : >"$first/holds.go"
  wait "$first_pid" || { cat "$first/out" >&2; return 1; }
  [ "$(jq -r '.governance.rung' "$(rec_file)")" = ungated ]
  no_strays
}

@test "hardening (supporting, proves no scenario): a moved lock that perl cannot give back is removed — its holder refuses, one record is written and nothing is left" {
  spec_log_needed
  local lk DEAD late first late_pid first_pid st code
  # 127: no perl on PATH. 0: a perl that says it did and did not.
  for code in 127 0; do
    rm -rf "$TARGET" "${BATS_TEST_TMPDIR}/late" "${BATS_TEST_TMPDIR}/first"
    mk_target
    late_holds_aside "$code"
    : >"$late/at_back.go"
    wait "$late_pid" || { cat "$late/out" >&2; return 1; }
    grep -q "rung 'ungated' recorded" "$late/out"
    : >"$first/holds.go"
    st=0; wait "$first_pid" || st=$?
    [ "$st" -eq 1 ] || { cat "$first/out" >&2; return 1; }
    grep -q 'was taken over' "$first/out"
    no_strays
  done
}

# mv_then DIR TEXT — DIR/bin/mv does the move that takes a lock aside, then runs
# TEXT (sh, with the run as $PPID and the lock name as $lock) before the run
# sees the move's result.
mv_then() {
  mkdir -p "$1/bin"
  {
    printf '#!/bin/sh\n'
    printf 'from=; to=; for a in "$@"; do from=$to; to=$a; done\n'
    printf 'case "$to" in */.onboarding.json.lock.stale.*) "%s" "$@"; lock=$from; %s; exit 0 ;; esac\n' "$(command -v mv)" "$2"
    printf 'exec "%s" "$@"\n' "$(command -v mv)"
  } >"$1/bin/mv"
  chmod +x "$1/bin/mv"
}

@test "hardening (supporting, proves no scenario): R38 what a run killed while breaking a lock left moved aside is removed by the next run — and nothing that is not its to remove" {
  spec_log_needed
  mk_target
  local lk DEAD killed="${BATS_TEST_TMPDIR}/killed" out="${BATS_TEST_TMPDIR}/elsewhere" pre
  dead_lock
  pre="$lk.stale"
  mv_then "$killed" 'kill -9 "$PPID"'
  run env PATH="$killed/bin:$PATH" bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 137 ] || { echo "$status: $output" >&2; return 1; }
  [ -n "$(find "$TARGET/.claude" -name '*.stale.*')" ]
  # A gone run's empty one; a live run's; a link out of the repository; one
  # that holds something else.
  mkdir "$pre.$DEAD.7" "$pre.$$.5" "$out" "$pre.$DEAD.11"
  printf '%s\n' "$DEAD" >"$pre.$$.5/pid"
  : >"$out/pid"
  ln -s "$out" "$pre.$DEAD.9"
  : >"$pre.$DEAD.11/keep"
  # Names no run gives a moved lock, and one of a process this run may not
  # signal (PID 1), which is not a process that is gone.
  mkdir "$pre.$DEAD" "$pre.$DEAD.x" "$pre.$DEAD.7.old" "$pre.manual" "$pre.1.3"
  choose ungated
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  [ "$(cd "$TARGET/.claude" && ls -d .onboarding.json.lock* | LC_ALL=C sort)" = \
    "$(printf '.onboarding.json.lock.stale.%s\n' "$$.5" "$DEAD.11" "$DEAD.9" \
      "$DEAD" "$DEAD.x" "$DEAD.7.old" manual 1.3 | LC_ALL=C sort)" ] \
    || { ls -A "$TARGET/.claude" >&2; return 1; }
  [ -e "$pre.$$.5/pid" ] && [ -e "$out/pid" ] && [ -e "$pre.$DEAD.11/keep" ]
}

@test "hardening (supporting, proves no scenario): R38 a run signalled while it has a lock moved aside gives it back, or removes it where the name is taken" {
  mk_target
  local lk DEAD sig="${BATS_TEST_TMPDIR}/signalled"
  dead_lock
  mv_then "$sig" 'kill -TERM "$PPID"'
  run env PATH="$sig/bin:$PATH" bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 143 ] || { echo "$status: $output" >&2; return 1; }
  [ -z "$(find "$TARGET/.claude" -name '*.stale.*')" ]
  [ "$(cat "$lk/pid")" = "$DEAD" ]
  mv_then "$sig" 'mkdir "$lock"; echo 1 >"$lock/pid"; kill -TERM "$PPID"'
  run env PATH="$sig/bin:$PATH" bash "$RECORD_SH" set-rung --repo "$TARGET" --rung ungated
  [ "$status" -eq 143 ] || { echo "$status: $output" >&2; return 1; }
  [ -z "$(find "$TARGET/.claude" -name '*.stale.*')" ]
  [ "$(cat "$lk/pid")" = 1 ]
  [ "$(ls -A "$lk")" = pid ]
}

@test "hardening (supporting, proves no scenario): CR-32 a lock with an empty PID file is a holder killed while writing it — waited for while fresh, broken once it is old" {
  mk_target
  local lk="$TARGET/.claude/.onboarding.json.lock"
  mkdir -p "$lk"
  : >"$lk/pid"
  # Dated ahead, so it is still fresh however long the run takes to reach it.
  touch -t 209901010000 "$lk"
  ONBOARD_RECORD_LOCK_TRIES=3 choose ungated
  [ "$status" -eq 1 ]
  grep -q 'another onboarding holds' <<<"$output"
  [ -f "$lk/pid" ]
  touch -t 200001010000 "$lk"
  ONBOARD_RECORD_LOCK_TRIES=3 choose ungated
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  grep -q 'broke a stale lock' <<<"$output"
  rung_is ungated
  [ "$(ls -A "$TARGET/.claude")" = "onboarding.json" ]
  # A `pid` that is not a file is not this script's: it is left where it is.
  rm -f "$(rec_file)"
  mkdir -p "$lk/pid"
  touch -t 200001010000 "$lk"
  ONBOARD_RECORD_LOCK_TRIES=3 choose ungated
  [ "$status" -eq 1 ]
  [ -d "$lk/pid" ]
  [ -z "$(find "$TARGET/.claude" -name '*.stale.*')" ]
}
