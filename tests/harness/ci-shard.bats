#!/usr/bin/env bats
#
# AB#1097 — CI runs the bats suites on a matrix of runners, and `quality` stays
# the one required check.
#
# scripts/ci/shard.sh assigns every tracked .bats file under tests/ to exactly
# one of N shards, packed longest-first by the measured time in
# tests/bar-timing.tsv, with the serial-sensitive files (AB#962's one list,
# `verification-bar.sh bats-serial-files`) all in one shard. `shard.sh --needs`
# is the `quality` job's verdict over its needed jobs' results. These tests run
# shard.sh against throwaway git repos (fixtures) and against this tree, run
# the real `quality` step against fixtures of `needs` results, and run
# `shard.sh --wiring` (ruby's YAML, as ci-runner-pin.bats does) on ci.yml and on
# mutated copies of it for the wiring those rely on. ci.yml's `lint` and
# `quality` jobs run that same --wiring, so the wiring is also checked outside
# the `bats` shards.
# tests/harness/verification-bar.bats runs ci.yml's two bats steps once per
# shard and checks that together they run every .bats file exactly once.

REPO="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
SHARD="${REPO}/scripts/ci/shard.sh"
CI_YML="${REPO}/.github/workflows/ci.yml"

# _fixture <serial list> <file>... — $FX: a git repo whose index holds each
# <file> (empty), this repo's shard.sh, a stub bar whose `bats-serial-files`
# prints <serial list> (space-separated, in that order), and an empty timing
# table (_table fills it).
_fixture() {
  local serial="$1" f
  shift
  FX="${BATS_TEST_TMPDIR}/fx"
  rm -rf "$FX"
  mkdir -p "$FX/scripts/ci" "$FX/scripts/drain" "$FX/tests"
  cp "$SHARD" "$FX/scripts/ci/shard.sh"
  # shellcheck disable=SC2086
  printf '%s\n' $serial >"$FX/scripts/drain/serial.list"
  cat >"$FX/scripts/drain/verification-bar.sh" <<'EOF'
#!/usr/bin/env bash
[ "${1:-}" = bats-serial-files ] || exit 64
cat "$(dirname "${BASH_SOURCE[0]}")/serial.list"
EOF
  for f in "$@"; do
    mkdir -p "$FX/${f%/*}"
    : >"$FX/$f"
  done
  : >"$FX/tests/bar-timing.tsv"
  git -C "$FX" init -q
  git -C "$FX" add -A
}

# _table <row>... — the fixture's timing table: one `<seconds> <tests> <path>`
# row per argument, tab-separated as the real table is.
_table() { printf '%s\n' "$@" | tr ' ' '\t' >"$FX/tests/bar-timing.tsv"; }

# _shards <n> — every shard's files as `<index> <path>` lines, through the
# default (`all`) listing.
_shards() {
  local n="$1" i=0 f
  while [ "$i" -lt "$n" ]; do
    while IFS= read -r f; do
      [ -z "$f" ] || echo "$i $f"
    done < <(bash "$FX/scripts/ci/shard.sh" --index "$i" --of "$n") || return 1
    i=$((i + 1))
  done
}

# _once <n> <file>... — 0 iff the n shards list each <file> exactly once and
# nothing else.
_once() {
  local n="$1" got want
  shift
  got="$(_shards "$n")" || { echo "a listing failed"; return 1; }
  want="$(printf '%s\n' "$@" | LC_ALL=C sort)"
  [ "$(cut -d' ' -f2 <<<"$got" | LC_ALL=C sort)" = "$want" ] \
    || { printf 'n=%s: the shards list:\n%s\nwant each of:\n%s\n' "$n" "$got" "$want"; return 1; }
}

# _mutated <sed-expr> — the fixture's shard.sh with exactly one line changed.
_mutated() {
  sed "$1" "$SHARD" >"$FX/scripts/ci/shard.sh"
  run diff "$SHARD" "$FX/scripts/ci/shard.sh"
  [ "$status" -eq 1 ] || { echo "mutation did not apply: $1"; return 1; }
  [ "$(grep -c '^[<>]' <<<"$output")" -eq 2 ] || { echo "mutation changed other than one line: $1"; return 1; }
}

@test "AB#1097: this tree's 4 shards run every tracked .bats file exactly once, with the serial-sensitive files in one shard, in the bar's order" {
  local i s holders=0 got want serial
  run bash "$SHARD" --check --of 4
  echo "$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"shard 3/4:"*"est"* ]]
  # the same, read independently of --check and of git
  want="$(cd "$REPO" && find tests -name '*.bats' | LC_ALL=C sort)"
  serial="$(bash "${REPO}/scripts/drain/verification-bar.sh" bats-serial-files)"
  got=""
  for i in 0 1 2 3; do
    got="${got}$(bash "$SHARD" --index "$i" --of 4)"$'\n'
    s="$(bash "$SHARD" --index "$i" --of 4 --part serial)"
    if [ -n "$s" ]; then
      holders=$((holders + 1))
      [ "$s" = "$serial" ]
    fi
  done
  [ "$holders" -eq 1 ]
  [ "$(grep -v '^$' <<<"$got" | LC_ALL=C sort)" = "$want" ]
}

@test "AB#1097: every file is assigned exactly once for 1 to 7 shards, more shards than files included" {
  local n
  _fixture "tests/s/x.bats tests/s/y.bats" tests/a.bats tests/b.bats tests/c.bats tests/s/x.bats tests/s/y.bats tests/notes.txt
  _table "5 1 tests/a.bats" "4 1 tests/b.bats" "3 1 tests/c.bats" "1 1 tests/s/x.bats" "1 1 tests/s/y.bats"
  for n in 1 2 3 4 5 6 7; do
    _once "$n" tests/a.bats tests/b.bats tests/c.bats tests/s/x.bats tests/s/y.bats
    run bash "$FX/scripts/ci/shard.sh" --check --of "$n"
    echo "$output"
    [ "$status" -eq 0 ]
  done
}

@test "AB#1097: files are packed longest first onto the least-loaded shard, ties to the lowest index" {
  _fixture "tests/s.bats" tests/s.bats tests/w4.bats tests/w5.bats tests/w6.bats tests/w7.bats tests/w8.bats
  # the serial file weighs 0 ms, so it is the last item and changes no load
  _table "0 1 tests/s.bats" "4 1 tests/w4.bats" "5 1 tests/w5.bats" "6 1 tests/w6.bats" "7 1 tests/w7.bats" "8 1 tests/w8.bats"
  # 8 -> 0; 7 -> 1; 6 -> 1 (7 < 8); 5 -> 0 (8 < 13); 4 -> 0 (13 = 13: lowest index)
  run bash "$FX/scripts/ci/shard.sh" --index 0 --of 2 --part pool
  [ "$output" = "$(printf '%s\n' tests/w4.bats tests/w5.bats tests/w8.bats)" ]
  run bash "$FX/scripts/ci/shard.sh" --index 1 --of 2 --part pool
  [ "$output" = "$(printf '%s\n' tests/w6.bats tests/w7.bats)" ]
}

@test "AB#1097: a new file the table does not list lands in exactly one shard, at the table's median weight; a stale row is ignored" {
  _fixture "tests/s.bats" tests/s.bats tests/a.bats tests/b.bats tests/c.bats tests/new.bats
  # The listed tracked files weigh s=0, a=3, b=2, c=1 s: the median of four is
  # the mean of the middle two, 1.5 s, which new weighs. A row for a file that
  # is no longer tracked (gone.bats, 500 s) is neither listed nor counted.
  _table "0 1 tests/s.bats" "3 1 tests/a.bats" "2 1 tests/b.bats" "1 1 tests/c.bats" "500 1 tests/gone.bats"
  _once 2 tests/s.bats tests/a.bats tests/b.bats tests/c.bats tests/new.bats
  # new = 1.5: a(3) -> 0; b(2) -> 1; new(1.5) -> 1 (2 < 3); c(1) -> 0 (3 < 3.5);
  # the serial group (0) -> 1 (3.5 < 4).
  # Counting gone, new would weigh 2 and the serial group go to shard 0;
  # weighing new 0, the pools would be a+new and b+c.
  run bash "$FX/scripts/ci/shard.sh" --index 0 --of 2 --part pool
  [ "$output" = "$(printf '%s\n' tests/a.bats tests/c.bats)" ]
  run bash "$FX/scripts/ci/shard.sh" --index 1 --of 2 --part pool
  [ "$output" = "$(printf '%s\n' tests/b.bats tests/new.bats)" ]
  run bash "$FX/scripts/ci/shard.sh" --index 1 --of 2 --part serial
  [ "$output" = tests/s.bats ]
  # a table that lists no tracked file at all still assigns every file once
  _table "# only a comment" "9 1 tests/gone.bats"
  _once 3 tests/s.bats tests/a.bats tests/b.bats tests/c.bats tests/new.bats
  run bash "$FX/scripts/ci/shard.sh" --check --of 3
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "AB#1097: the serial files share one shard, listed in the bar's order by its serial part and never by a pool; they weigh their sum times the pool's 4 jobs" {
  local i holders=0 s
  _fixture "tests/z.bats tests/m.bats" tests/z.bats tests/m.bats tests/a.bats tests/b.bats tests/c.bats
  # serial z+m = 2 s, x4 = 8 s: heavier than a (7 s), so it is packed first
  _table "1 1 tests/z.bats" "1 1 tests/m.bats" "7 1 tests/a.bats" "1 1 tests/b.bats" "1 1 tests/c.bats"
  for i in 0 1 2; do
    s="$(bash "$FX/scripts/ci/shard.sh" --index "$i" --of 3 --part serial)"
    if [ -n "$s" ]; then
      holders=$((holders + 1))
      [ "$i" -eq 0 ]
      [ "$s" = "$(printf '%s\n' tests/z.bats tests/m.bats)" ]
    fi
    run bash "$FX/scripts/ci/shard.sh" --index "$i" --of 3 --part pool
    [[ "$output" != *tests/z.bats* && "$output" != *tests/m.bats* ]]
  done
  [ "$holders" -eq 1 ]
  run bash "$FX/scripts/ci/shard.sh" --index 1 --of 3 --part pool
  [ "$output" = tests/a.bats ]
  # `all` is the serial part, then the pool
  run bash "$FX/scripts/ci/shard.sh" --index 0 --of 3
  [ "$(sed -n '1p;2p' <<<"$output")" = "$(printf '%s\n' tests/z.bats tests/m.bats)" ]
}

@test "AB#1097: --check has teeth -- a listing that drops a file, repeats one or splits the serial files is red" {
  local nl=$'\n'
  _fixture "tests/s1.bats tests/s2.bats" tests/s1.bats tests/s2.bats tests/a.bats tests/b.bats tests/c.bats tests/d.bats
  _table "1 1 tests/s1.bats" "1 1 tests/s2.bats" "4 1 tests/a.bats" "3 1 tests/b.bats" "2 1 tests/c.bats" "1 1 tests/d.bats"
  run bash "$FX/scripts/ci/shard.sh" --check --of 3
  echo "$output"
  [ "$status" -eq 0 ]
  # a pool listing that drops b
  _mutated 's#\$2 == "pool" {#$2 == "pool" \&\& $3 != "tests/b.bats" {#'
  run bash "$FX/scripts/ci/shard.sh" --check --of 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"never run:${nl}tests/b.bats${nl}run twice:${nl}not a"* ]]
  # a pool listing that ignores the index: every file in every shard
  _mutated 's#\$1 == i "" \&\& \$2 == "pool"#$2 == "pool"#'
  run bash "$FX/scripts/ci/shard.sh" --check --of 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"run twice:${nl}tests/a.bats${nl}"* ]]
  # a serial listing that ignores the index: the serial files in every shard
  _mutated 's#\$1 == i "" \&\& \$2 == "serial"#$2 == "serial"#'
  run bash "$FX/scripts/ci/shard.sh" --check --of 3
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"FAIL: 3 shards hold the serial-sensitive files, want exactly 1"* ]]
}

@test "AB#1097: --check holds the shards to find's .bats files, not to the tracked listing it splits -- a file that listing drops, or one git does not track, is red" {
  local nl=$'\n'
  _fixture "tests/s.bats" tests/s.bats tests/a.bats tests/b.bats tests/c.bats
  _table "1 1 tests/s.bats" "3 1 tests/a.bats" "2 1 tests/b.bats" "1 1 tests/c.bats"
  run bash "$FX/scripts/ci/shard.sh" --check --of 2
  echo "$output"
  [ "$status" -eq 0 ]
  # the tracked listing loses b: every shard and the listing agree, find does not
  _mutated "s#/\\\\[.]bats[$]/' | LC_ALL=C sort#/[.]bats\$/ \\&\\& !/b[.]bats/' | LC_ALL=C sort#"
  run bash "$FX/scripts/ci/shard.sh" --check --of 2
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"never run:${nl}tests/b.bats${nl}run twice:${nl}not a"* ]]
  # a .bats file on disk that git does not track runs in no shard
  cp "$SHARD" "$FX/scripts/ci/shard.sh"
  : >"$FX/tests/stray.bats"
  run bash "$FX/scripts/ci/shard.sh" --check --of 2
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"never run:${nl}tests/stray.bats${nl}run twice:"* ]]
}

@test "AB#1097: a tracked .bats path holding anything outside [A-Za-z0-9._/-] is refused (65), never dropped or globbed -- a quote, a backslash, a tab, a newline, a glob character, a space, a non-ASCII letter" {
  local name
  for name in 'q"x.bats' 'b\x.bats' $'t\tx.bats' $'n\nx.bats' $'x.bats\n' '[a].bats' 'a*.bats' 'a b.bats' $'\xc3\xa9.bats'; do
    _fixture "tests/s.bats" tests/s.bats tests/a.bats
    _table "1 1 tests/s.bats" "2 1 tests/a.bats"
    : >"$FX/tests/$name"
    git -C "$FX" add -A
    run bash "$FX/scripts/ci/shard.sh" --index 0 --of 2
    echo "$(printf '%q' "$name"): $status: $output"
    [ "$status" -eq 65 ]
    [[ "$output" == *"a tracked .bats path holds a character outside [A-Za-z0-9._/-]"* ]]
    run bash "$FX/scripts/ci/shard.sh" --check --of 2
    [ "$status" -eq 65 ]
  done
  # a tracked file that does not name .bats may hold anything; it is not run
  _fixture "tests/s.bats" tests/s.bats tests/a.bats
  _table "1 1 tests/s.bats" "2 1 tests/a.bats"
  : >"$FX/tests/notes with space.txt"
  git -C "$FX" add -A
  run bash "$FX/scripts/ci/shard.sh" --check --of 2
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "AB#1097: the quality verdict passes only when every needed result is success -- a failed, skipped or cancelled shard, or no result at all, is red" {
  run bash "$SHARD" --needs success success
  echo "$output"
  [ "$status" -eq 0 ]
  local bad
  for bad in failure skipped cancelled "" Success; do
    run bash "$SHARD" --needs success "$bad"
    echo "$output"
    [ "$status" -eq 1 ]
    [[ "$output" == *"FAIL: need 2: ${bad:-<empty>} (only success passes)"* ]]
  done
  run bash "$SHARD" --needs
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"refusing a vacuous pass"* ]]
}

# _quality_step — the run: block of ci.yml's quality job's verdict step: its one
# step whose env carries NEEDS_RESULTS.
_quality_step() {
  ruby -ryaml -e '
    steps = YAML.safe_load(File.read(ARGV[0]), aliases: true)["jobs"]["quality"]["steps"]
    runs = steps.select { |s| s.is_a?(Hash) && s.key?("run") && (s["env"] || {}).key?("NEEDS_RESULTS") }
    abort("#{runs.size} verdict steps in jobs.quality, expected 1") unless runs.size == 1
    print runs[0]["run"]' "$CI_YML"
}

@test "AB#1097: ci.yml's quality step, run on fixtures of the needs results Actions joins, is red unless every job succeeded" {
  local script results
  script="$(_quality_step)"
  [ -n "$script" ]
  printf '%s\n' "$script" >"${BATS_TEST_TMPDIR}/quality.sh"
  # NEEDS_RESULTS is `join(needs.*.result, ' ')`: lint, then the bats matrix's
  # one aggregate result (failure if any shard failed)
  for results in "success success"; do
    run env -i PATH="$PATH" LANG=C.UTF-8 NEEDS_RESULTS="$results" bash -e -c "cd '$REPO' && bash -e '${BATS_TEST_TMPDIR}/quality.sh'"
    echo "$results => $status: $output"
    [ "$status" -eq 0 ]
  done
  for results in "success failure" "failure success" "success skipped" "skipped skipped" "success cancelled" "cancelled cancelled" ""; do
    run env -i PATH="$PATH" LANG=C.UTF-8 NEEDS_RESULTS="$results" bash -e -c "cd '$REPO' && bash -e '${BATS_TEST_TMPDIR}/quality.sh'"
    echo "$results => $status: $output"
    [ "$status" -eq 1 ]
    [[ "$output" == *FAIL:* ]]
  done
}

# The wiring the tests above rely on is checked by `shard.sh --wiring`, which
# ci.yml's `lint` job (it needs nothing) and `quality` itself run as well: a
# check that ran only here, inside a `bats` shard, could be the very failure
# that a broken wiring stops `quality` from reading. See shard.sh's _wiring_rb
# for what it checks; the tests below run it on ci.yml and on mutated copies.
_wiring() { bash "$SHARD" --wiring "$1"; }

@test "AB#1097: ci.yml is wired: quality needs every other job, always, runs the wiring check and the verdict; lint runs the wiring check and needs nothing; 4 fail-fast-off shards; nothing skips or softens a job" {
  run _wiring "$CI_YML"
  echo "$output"
  [ "$status" -eq 0 ]
  [ "$output" = "ok:   $CI_YML is wired; --needs passes only all-success" ]
  # with no argument it checks this tree's ci.yml, as the lint and quality steps call it
  run bash "$SHARD" --wiring
  echo "$output"
  [ "$status" -eq 0 ]
}

# _red_wiring <sed-expr> <expected line> — ci.yml with one line edited is red,
# for the expected reason.
_red_wiring() {
  local w="${BATS_TEST_TMPDIR}/ci.yml"
  sed "$1" "$CI_YML" >"$w"
  ! cmp -s "$CI_YML" "$w" || { echo "mutation did not apply: $1"; return 1; }
  run _wiring "$w"
  echo "$output"
  [ "$status" -eq 1 ] || { echo "NOT RED: $1"; return 1; }
  [[ "$output" == *"$2"* ]] || { echo "red, but not for: $2"; return 1; }
}

# _red_wiring_rb <ruby statement on wf> <expected line> — ci.yml, parsed, edited
# by the statement and written back as YAML, is red for the expected reason.
# The same round trip with no edit must stay green, so only the edit is judged.
_red_wiring_rb() {
  local w="${BATS_TEST_TMPDIR}/ci-rb.yml"
  ruby -ryaml -e '
    wf = YAML.safe_load(File.read(ARGV[0]), aliases: true)
    before = wf.to_yaml
    eval(ARGV[2]) unless ARGV[2].empty?
    abort("mutation did not apply: #{ARGV[2]}") if !ARGV[2].empty? && wf.to_yaml == before
    File.write(ARGV[1], wf.to_yaml)' "$CI_YML" "$w" "$1" || return 1
  run _wiring "$w"
  echo "$output"
  if [ -z "$1" ]; then
    [ "$status" -eq 0 ] || { echo "the unedited round trip is red"; return 1; }
    return 0
  fi
  [ "$status" -eq 1 ] || { echo "NOT RED: $1"; return 1; }
  [[ "$output" == *"$2"* ]] || { echo "red, but not for: $2"; return 1; }
}

@test "AB#1097: the wiring check has teeth -- a quality that skips a job's result, may itself be skipped, or a shard count from the matrix value, fail-fast, an unpinned checkout or no shard check is red" {
  _red_wiring 's#^    needs: \[lint, bats\]$#    needs: [lint]#' "quality.needs is"
  _red_wiring 's#^    if: always()$#    if: success()#' "quality.if is"
  _red_wiring 's#^    if: always()$#    if: ${{ !cancelled() }}#' "quality.if is"
  _red_wiring "s#join(needs.\*.result, ' ')#join(needs.lint.result, ' ')#" "quality's step env is"
  _red_wiring 's#^      fail-fast: false .*#      fail-fast: true#' "fail-fast is true"
  _red_wiring 's#^      SHARD_INDEX: .*#      SHARD_INDEX: ${{ matrix.shard }}#' "bats.env.SHARD_INDEX is"
  _red_wiring 's#^      SHARD_COUNT: .*#      SHARD_COUNT: 4#' "bats.env.SHARD_COUNT is"
  _red_wiring 's#^        shard: \[0, 1, 2, 3\]$#        shard: [0, 1, 2]#' "bats.strategy.matrix is"
  _red_wiring 's#actions/checkout@[0-9a-f]\{40\}#actions/checkout@v4#' "uses actions/checkout@v4"
  _red_wiring 's#bash scripts/ci/shard.sh --check --of "\$SHARD_COUNT"#true#' "runs no shard check"
}

@test "AB#1097: the wiring check refuses what would skip or soften a job quality reads -- continue-on-error, a non-quality if or needs, a step if or shell, defaults, a lint or quality without the check, a weakened verdict, an edited suite step, an env that overrides what a pinned step runs, a checkout of another tree" {
  local pool='wf["jobs"]["bats"]["steps"].find { |s| s["name"].to_s.start_with?("BATS requirements") }'
  local verdict='wf["jobs"]["quality"]["steps"].find { |s| s["name"] == "Every needed job succeeded" }'
  local w_lint='wf["jobs"]["lint"]["steps"].reject! { |s| s["run"].to_s.strip == "bash scripts/ci/shard.sh --wiring" }'
  local w_q='wf["jobs"]["quality"]["steps"].reject! { |s| s["run"].to_s.strip == "bash scripts/ci/shard.sh --wiring" }'
  _red_wiring_rb '' ''
  _red_wiring_rb 'wf["jobs"]["bats"]["continue-on-error"] = true' "jobs.bats.continue-on-error is true"
  _red_wiring_rb 'wf["jobs"]["lint"]["continue-on-error"] = "${{ true }}"' "jobs.lint.continue-on-error is"
  _red_wiring_rb 'wf["jobs"]["quality"]["continue-on-error"] = true' "jobs.quality.continue-on-error is true"
  _red_wiring_rb "${pool}[\"continue-on-error\"] = true" "sets continue-on-error: true"
  _red_wiring_rb "${verdict}[\"continue-on-error\"] = true" "(Every needed job succeeded) sets continue-on-error: true"
  _red_wiring_rb 'wf["jobs"]["lint"]["if"] = "github.event_name == '"'"'push'"'"'"' "jobs.lint.if is"
  _red_wiring_rb 'wf["jobs"]["bats"]["if"] = "always()"' "jobs.bats.if is"
  _red_wiring_rb "${pool}[\"if\"] = \"false\"" "sets if: \"false\""
  _red_wiring_rb "${verdict}[\"if\"] = \"success()\"" "(Every needed job succeeded) sets if:"
  _red_wiring_rb 'wf["jobs"]["lint"]["needs"] = ["bats"]' "jobs.lint.needs is"
  _red_wiring_rb 'wf["jobs"]["bats"]["needs"] = "lint"' "jobs.bats.needs is"
  _red_wiring_rb "${pool}[\"shell\"] = \"bash {0} || true\"" "sets shell:"
  _red_wiring_rb 'wf["defaults"] = { "run" => { "shell" => "bash {0} || true" } }' "workflow sets defaults"
  _red_wiring_rb 'wf["jobs"]["bats"]["defaults"] = { "run" => { "shell" => "bash {0} || true" } }' "jobs.bats sets defaults"
  _red_wiring_rb "$w_lint" "jobs.lint does not run \`bash scripts/ci/shard.sh --wiring\`"
  _red_wiring_rb "$w_q" "quality's run steps are"
  _red_wiring_rb "${verdict}[\"run\"] = \"bash scripts/ci/shard.sh --needs success\\n\"" "quality's run steps are"
  _red_wiring_rb "${verdict}[\"env\"][\"EXTRA\"] = \"x\"" "quality's step env is"
  _red_wiring_rb "${pool}[\"run\"] = ${pool}[\"run\"].sub(\" --no-parallelize-within-files\", \"\")" "suite steps are not exactly"
  _red_wiring_rb 'wf["jobs"]["bats"]["steps"].find { |s| s["name"].to_s.start_with?("BATS serial") }["run"] += "true\n"' "suite steps are not exactly"
  _red_wiring_rb 'wf["jobs"]["bats"]["steps"] << { "name" => "x", "run" => "bats tests/harness/ci-shard.bats\n" }' "suite steps are not exactly"
  # an env override under the pinned run text: every leg running shard 0 of 4
  # drops shards 1-3's files, and verification-bar.bats sets the numbers itself
  _red_wiring_rb "${pool}[\"env\"] = { \"SHARD_INDEX\" => \"0\", \"SHARD_COUNT\" => \"4\" }" "(BATS requirements + harness minus the serial-sensitive files (single --jobs pool)) sets env:"
  _red_wiring_rb 'wf["jobs"]["bats"]["steps"].find { |s| s["name"].to_s.start_with?("Shard check") }["env"] = { "SHARD_COUNT" => "1" }' "(Shard check (every tracked .bats file in exactly one shard)) sets env:"
  _red_wiring_rb 'wf["jobs"]["bats"]["env"]["BASH_ENV"] = "x"' "bats.env also sets [\"BASH_ENV\"]"
  _red_wiring_rb 'wf["jobs"]["lint"]["env"] = { "BASH_ENV" => "x" }' "jobs.lint sets env"
  _red_wiring_rb 'wf["jobs"]["quality"]["env"] = { "NEEDS_RESULTS" => "success" }' "jobs.quality sets env"
  _red_wiring_rb 'wf["env"] = { "BASH_ENV" => "x" }' "workflow sets env"
  # a checkout of another ref or repository: every pinned step, the wiring
  # check and verification-bar.bats included, would run on that tree instead
  _red_wiring_rb 'wf["jobs"]["bats"]["steps"][0]["with"]["ref"] = "main"' "jobs.bats.steps[0] (actions/checkout@"
  _red_wiring_rb 'wf["jobs"]["lint"]["steps"][0]["with"]["repository"] = "someone/fork"' "jobs.lint.steps[0] (actions/checkout@"
  _red_wiring_rb 'wf["jobs"]["quality"]["steps"][0]["with"] = { "ref" => "main" }' "jobs.quality.steps[0] (actions/checkout@"
  _red_wiring_rb "${pool}[\"working-directory\"] = \"tests\"" "sets working-directory: \"tests\""
}

@test "AB#1097: the wiring check pins every job's steps -- a step that writes GITHUB_ENV or GITHUB_PATH, an edited install, fingerprint or scan, a dropped, moved or extra step, or an extra step key is red" {
  local bats_install='wf["jobs"]["bats"]["steps"].find { |s| s["name"] == "Install pinned bats" }'
  # a step writing the job's env file under the pinned shard steps: every leg
  # would run shard 0, or BASH_ENV would run anything first
  _red_wiring_rb 'wf["jobs"]["bats"]["steps"].insert(6, { "name" => "x", "run" => %q(echo "SHARD_INDEX=0" >> "$GITHUB_ENV") + "\n" })' "jobs.bats.steps[6] (x) is not step 6 of jobs.bats as pinned in scripts/ci/shard.sh"
  _red_wiring_rb 'wf["jobs"]["bats"]["steps"].insert(1, { "name" => "x", "run" => %q(echo "BASH_ENV=$PWD/x.sh" >> "$GITHUB_ENV") + "\n" })' "jobs.bats.steps[1] (x) is not step 1 of jobs.bats"
  _red_wiring_rb 'wf["jobs"]["lint"]["steps"].insert(2, { "run" => %q(echo "BASH_ENV=$PWD/x.sh" >> "$GITHUB_ENV") + "\n" })' "jobs.lint.steps[2] (echo "
  # a stub bats first on PATH, from the pinned install or from a step of its own
  _red_wiring_rb "${bats_install}[\"run\"] = ${bats_install}[\"run\"].sub('\"\$dest/bin\"', '\"\$GITHUB_WORKSPACE/stub\"')" "(Install pinned bats) is not step 3 of jobs.bats"
  _red_wiring_rb 'wf["jobs"]["quality"]["steps"].insert(2, { "run" => %q(echo "$PWD/stub" >> "$GITHUB_PATH") + "\n" })' "jobs.quality.steps[2] (echo "
  # an edited fingerprint or secret scan
  _red_wiring_rb 'wf["jobs"]["lint"]["steps"][1]["run"] += %q(echo "X=1" >> "$GITHUB_ENV") + "\n"' "jobs.lint.steps[1] (Toolchain fingerprint) is not step 1 of jobs.lint"
  _red_wiring_rb 'wf["jobs"]["lint"]["steps"].find { |s| s["name"] == "Secret scan (gitleaks, history)" }["run"].sub!("--redact", "--exit-code 0 --redact")' "(Secret scan (gitleaks, history)) is not step 6 of jobs.lint"
  # a dropped, moved or extra step, an extra step key
  _red_wiring_rb 'wf["jobs"]["lint"]["steps"].reject! { |s| s["name"] == "Validate config & agents" }' "jobs.lint has 7 steps; scripts/ci/shard.sh pins 8"
  _red_wiring_rb 's = wf["jobs"]["bats"]["steps"]; s[5], s[6] = s[6], s[5]' "jobs.bats.steps[5] (Shard check"
  _red_wiring_rb 'wf["jobs"]["quality"]["steps"] << { "run" => "true" }' "jobs.quality has 4 steps; scripts/ci/shard.sh pins 3"
  _red_wiring_rb 'wf["jobs"]["bats"]["steps"][1]["id"] = "fp"' "jobs.bats.steps[1] (Toolchain fingerprint) is not step 1 of jobs.bats"
}

@test "AB#1097: the wiring check allowlists the jobs and their keys -- a job name (another job answering as quality), another job or reusable workflow, a container, another runner, strategy key or checkout sha is red" {
  _red_wiring_rb 'wf["jobs"]["lint"]["name"] = "quality"' "jobs.lint sets name; lint may set only runs-on, steps"
  _red_wiring_rb 'wf["jobs"]["quality"]["name"] = "aggregator"' "jobs.quality sets name; quality may set only needs, if, runs-on, steps"
  _red_wiring_rb 'wf["jobs"]["bats"]["name"] = "bats"' "jobs.bats sets name; bats may set only runs-on, strategy, env, steps"
  _red_wiring_rb 'wf["jobs"]["quality"]["container"] = "ubuntu:latest"' "jobs.quality sets container;"
  _red_wiring_rb 'wf["jobs"]["bats"]["services"] = { "db" => { "image" => "postgres" } }' "jobs.bats sets services;"
  _red_wiring_rb 'wf["jobs"]["lint"]["timeout-minutes"] = 1' "jobs.lint sets timeout-minutes;"
  _red_wiring_rb 'wf["jobs"]["extra"] = { "uses" => "someorg/somerepo/.github/workflows/x.yml@main", "secrets" => "inherit" }; wf["jobs"]["quality"]["needs"] << "extra"' "jobs are bats, extra, lint, quality; want exactly bats, lint, quality"
  _red_wiring_rb 'wf["jobs"]["quality"]["runs-on"] = "ubuntu-latest"' "jobs.quality.runs-on is \"ubuntu-latest\", want ubuntu-24.04"
  _red_wiring_rb 'wf["jobs"]["bats"]["runs-on"] = ["self-hosted"]' "jobs.bats.runs-on is"
  _red_wiring_rb 'wf["jobs"]["bats"]["strategy"]["max-parallel"] = 1' "bats.strategy sets max-parallel; want only fail-fast and matrix"
  _red_wiring_rb 'wf["jobs"]["quality"]["steps"][0]["uses"] = "actions/checkout@" + "a" * 40' "jobs.quality uses actions/checkout@aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa, want actions/checkout@11d5960a326750d5838078e36cf38b85af677262"
  _red_wiring_rb 'wf["concurrency"] = { "group" => "x", "cancel-in-progress" => true }' "workflow sets concurrency; it may set only name, on, permissions and jobs"
}

@test "AB#1097: the wiring check reads every form of on -- pull_request_target or another trigger as a mapping key, a list or a string, or a filtered trigger, is red; the same two triggers as a list are green" {
  local w="${BATS_TEST_TMPDIR}/ci.yml" on='(wf["on"] || wf[true])'
  _red_wiring 's#^  pull_request:$#  pull_request_target:#' "runs on pull_request_target"
  _red_wiring '/^  pull_request:$/d;/^  workflow_call:$/d;s#^on:$#on: [pull_request, pull_request_target, workflow_call]#' "runs on pull_request_target"
  _red_wiring '/^  pull_request:$/d;/^  workflow_call:$/d;s#^on:$#on: pull_request_target#' "runs on pull_request_target"
  _red_wiring '/^  pull_request:$/d;/^  workflow_call:$/d;s#^on:$#on: [pull_request, workflow_call, workflow_dispatch]#' "want exactly pull_request and workflow_call"
  _red_wiring '/^  pull_request:$/d;/^  workflow_call:$/d;s#^on:$#on: pull_request#' "want exactly pull_request and workflow_call"
  _red_wiring_rb "${on}[\"pull_request\"] = { \"types\" => [\"closed\"] }" "on: sets pull_request with a filter, type or input"
  _red_wiring_rb "${on}[\"workflow_call\"] = { \"secrets\" => { \"t\" => { \"required\" => false } } }" "on: sets workflow_call with a filter, type or input"
  # the two triggers written as a list, in either order, are the same triggers
  sed '/^  pull_request:$/d;/^  workflow_call:$/d;s#^on:$#on: [workflow_call, pull_request]#' "$CI_YML" >"$w"
  ! cmp -s "$CI_YML" "$w"
  run _wiring "$w"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "AB#1097: the wiring check refuses YAML ruby reads silently -- a second document, a duplicate key (on and true included) or a merge key, each of which ruby reads silently, is red" {
  local w="${BATS_TEST_TMPDIR}/ci.yml"
  { cat "$CI_YML"; printf -- '---\non: pull_request_target\n'; } >"$w"
  run _wiring "$w"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"holds 2 YAML documents, want exactly 1"* ]]
  _red_wiring '/^  contents: read$/d;s#^permissions:$#permissions: {contents: write, contents: read}#' "document 0.permissions: key contents appears twice"
  _red_wiring 's#^name: ci$#true: [pull_request_target]#' "key on appears twice"
  _red_wiring 's#^  contents: read$#  <<: {contents: read}#' "document 0.permissions: a merge key (<<)"
}

@test "AB#1097: --wiring also proves the verdict -- a --needs that passes a skipped, failed or missing result is red there, before quality trusts it" {
  _fixture "tests/s.bats" tests/s.bats
  run bash "$FX/scripts/ci/shard.sh" --wiring "$CI_YML"
  echo "$output"
  [ "$status" -eq 0 ]
  # a skipped need passes
  _mutated 's#if \[ "\$r" = success \]; then#if [ "$r" = success ] || [ "$r" = skipped ]; then#'
  run bash "$FX/scripts/ci/shard.sh" --wiring "$CI_YML"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"--needs is green on: success skipped"* ]]
  # every verdict passes
  _mutated 's#^  return "\$bad"$#  return 0#'
  run bash "$FX/scripts/ci/shard.sh" --wiring "$CI_YML"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"--needs is green on: failure success"* ]]
  # no result at all passes
  _mutated 's#^    return 1$#    return 0#'
  run bash "$FX/scripts/ci/shard.sh" --wiring "$CI_YML"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"--needs is green on no result"* ]]
  # main's --needs branch ignores the verdict
  _mutated 's#^    _needs "\$@"$#    _needs "$@" || true#'
  run bash "$FX/scripts/ci/shard.sh" --wiring "$CI_YML"
  echo "$output"
  [ "$status" -eq 1 ]
  [[ "$output" == *"--needs is green on: success failure"* ]]
}

@test "AB#1097: --wiring fails closed (65) with no ruby or no ci.yml, and refuses extra arguments (64)" {
  local bin="${BATS_TEST_TMPDIR}/noruby"
  mkdir -p "$bin"
  ln -s "$(command -v dirname)" "$bin/dirname"
  run env PATH="$bin" "$BASH" "$SHARD" --wiring "$CI_YML"
  echo "$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"ruby is required"* ]]
  run bash "$SHARD" --wiring "${BATS_TEST_TMPDIR}/absent.yml"
  echo "$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"no ci.yml at"* ]]
  run bash "$SHARD" --wiring "$CI_YML" extra
  [ "$status" -eq 64 ]
}

@test "AB#1097: bad input is refused -- usage (64) for a missing or out-of-range argument, bad data (65) for a malformed or repeated row, an untracked serial file, a path with a space, or no .bats file" {
  _fixture "tests/s.bats" tests/s.bats tests/a.bats
  _table "1 1 tests/s.bats" "2 1 tests/a.bats"
  local sh="$FX/scripts/ci/shard.sh"
  run bash "$sh"
  [ "$status" -eq 64 ]
  run bash "$sh" --index 0
  [ "$status" -eq 64 ]
  run bash "$sh" --index 2 --of 2
  [ "$status" -eq 64 ]
  run bash "$sh" --index 0 --of 0
  [ "$status" -eq 64 ]
  run bash "$sh" --index x --of 2
  [ "$status" -eq 64 ]
  run bash "$sh" --index 0 --of 2 --part some
  [ "$status" -eq 64 ]
  run bash "$sh" --index 0 --of 2
  [ "$status" -eq 0 ]
  # a malformed row, a repeated row
  _table "1 1 tests/s.bats" "two 1 tests/a.bats"
  run bash "$sh" --index 0 --of 2
  echo "$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"line 2 is not <seconds> <tests> <path.bats>"* ]]
  run bash "$sh" --check --of 2
  echo "$output"
  [ "$status" -eq 65 ]
  _table "1 1 tests/s.bats" "2 1 tests/a.bats" "3 1 tests/a.bats"
  run bash "$sh" --index 0 --of 2
  echo "$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"lists tests/a.bats again"* ]]
  # a serial file that is not tracked
  _table "1 1 tests/s.bats"
  printf 'tests/s.bats\ntests/gone.bats\n' >"$FX/scripts/drain/serial.list"
  run bash "$sh" --index 0 --of 2
  echo "$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"serial file is not a tracked .bats file under tests/: tests/gone.bats"* ]]
  # a path holding a space (the CI steps word-split the list)
  printf 'tests/s.bats\n' >"$FX/scripts/drain/serial.list"
  : >"$FX/tests/a b.bats"
  git -C "$FX" add -A
  run bash "$sh" --index 0 --of 2
  echo "$output"
  [ "$status" -eq 65 ]
  [[ "$output" == *"holds a character outside [A-Za-z0-9._/-]"* ]]
  # no tracked .bats file at all
  _fixture "tests/s.bats" tests/notes.txt
  run bash "$FX/scripts/ci/shard.sh" --check --of 2
  echo "$output"
  [ "$status" -eq 65 ]
}
