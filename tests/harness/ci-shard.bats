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
# the real `quality` step against fixtures of `needs` results, and parse ci.yml
# (ruby's YAML, as ci-runner-pin.bats does) for the wiring those rely on.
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
  # the same, read independently of --check
  want="$(git -C "$REPO" ls-files tests | grep '\.bats$' | LC_ALL=C sort)"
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

# _quality_step — the run: block of ci.yml's quality job's one step that runs.
_quality_step() {
  ruby -ryaml -e '
    steps = YAML.safe_load(File.read(ARGV[0]), aliases: true)["jobs"]["quality"]["steps"]
    runs = steps.select { |s| s.is_a?(Hash) && s.key?("run") }
    abort("#{runs.size} run steps in jobs.quality, expected 1") unless runs.size == 1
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

# The wiring the tests above rely on, checked on a parsed ci.yml: `quality`
# needs every other job, runs always, and feeds the verdict the joined needs
# results; the bats job is a fail-fast-off matrix of 4 shards whose SHARD_INDEX
# and SHARD_COUNT are Actions' own strategy numbers, and runs the shard check
# before its first suite; every action is checkout pinned by full commit sha;
# the workflow reads contents only and never runs on pull_request_target.
_wiring_rb() {
  cat <<'RUBY'
wf = YAML.safe_load(File.read(ARGV[0]), aliases: true)
bad = []
jobs = wf["jobs"]
others = jobs.keys - ["quality"]
q = jobs["quality"] || {}
needs = Array(q["needs"]).sort
bad << "quality.needs is #{needs.inspect}, want every other job #{others.sort.inspect}" unless needs == others.sort && !others.empty?
bad << "quality.if is #{q["if"].inspect}, want always()" unless q["if"].to_s.strip == "always()"
qruns = Array(q["steps"]).select { |s| s.is_a?(Hash) && s.key?("run") }
qenv = qruns.map { |s| (s["env"] || {})["NEEDS_RESULTS"] }
bad << "quality's step env NEEDS_RESULTS is #{qenv.inspect}" unless qenv == ["${{ join(needs.*.result, ' ') }}"]
bad << "quality's step does not run shard.sh --needs $NEEDS_RESULTS" unless qruns.size == 1 && qruns[0]["run"].lines.map(&:strip).include?("bash scripts/ci/shard.sh --needs $NEEDS_RESULTS")
b = jobs["bats"] || {}
st = b["strategy"] || {}
bad << "bats.strategy.fail-fast is #{st["fail-fast"].inspect}, want false" unless st["fail-fast"] == false
m = st["matrix"]
bad << "bats.strategy.matrix is #{m.inspect}, want shard: [0, 1, 2, 3]" unless m == { "shard" => [0, 1, 2, 3] }
env = b["env"] || {}
bad << "bats.env.SHARD_INDEX is #{env["SHARD_INDEX"].inspect}" unless env["SHARD_INDEX"] == "${{ strategy.job-index }}"
bad << "bats.env.SHARD_COUNT is #{env["SHARD_COUNT"].inspect}" unless env["SHARD_COUNT"] == "${{ strategy.job-total }}"
steps = Array(b["steps"])
chk = steps.index { |s| s.is_a?(Hash) && s["run"].to_s.strip == 'bash scripts/ci/shard.sh --check --of "$SHARD_COUNT"' }
suite = steps.index { |s| s.is_a?(Hash) && s["run"].to_s.lines.any? { |l| l =~ /\A\s*bats\s+(?!--version)/ } }
bad << "bats runs no shard check before its first suite (check #{chk.inspect}, suite #{suite.inspect})" unless chk && suite && chk < suite
jobs.each do |id, j|
  Array(j["steps"]).each do |s|
    next unless s.is_a?(Hash) && s.key?("uses")
    bad << "jobs.#{id} uses #{s["uses"]}, want actions/checkout pinned by full sha" unless s["uses"] =~ /\Aactions\/checkout@[0-9a-f]{40}\z/
  end
  bad << "jobs.#{id} sets its own permissions" if j.key?("permissions")
end
bad << "permissions is #{wf["permissions"].inspect}, want contents: read" unless wf["permissions"] == { "contents" => "read" }
on = wf["on"] || wf[true]
bad << "runs on pull_request_target" if on.is_a?(Hash) && on.key?("pull_request_target")
puts bad
exit(bad.empty? ? 0 : 1)
RUBY
}

_wiring() { ruby -ryaml -e "$(_wiring_rb)" "$1"; }

@test "AB#1097: ci.yml wires quality to need every other job, always, on the joined results; 4 fail-fast-off shards on Actions' own index; checkout pinned by sha; contents: read" {
  run _wiring "$CI_YML"
  echo "$output"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "AB#1097: the wiring check has teeth -- a quality that skips a job's result, may itself be skipped, or a shard count from the matrix value, fail-fast, an unpinned checkout or no shard check is red" {
  local w="${BATS_TEST_TMPDIR}/ci.yml"
  _red_wiring() {
    sed "$1" "$CI_YML" >"$w"
    ! cmp -s "$CI_YML" "$w" || { echo "mutation did not apply: $1"; return 1; }
    run _wiring "$w"
    echo "$output"
    [ "$status" -eq 1 ] || { echo "NOT RED: $1"; return 1; }
    [[ "$output" == *"$2"* ]] || { echo "red, but not for: $2"; return 1; }
  }
  _red_wiring 's#^    needs: \[lint, bats\]$#    needs: [lint]#' "quality.needs is"
  _red_wiring 's#^    if: always()$#    if: success()#' "quality.if is"
  _red_wiring 's#^    if: always()$#    if: ${{ !cancelled() }}#' "quality.if is"
  _red_wiring "s#join(needs.\*.result, ' ')#join(needs.lint.result, ' ')#" "NEEDS_RESULTS is"
  _red_wiring 's#^      fail-fast: false .*#      fail-fast: true#' "fail-fast is true"
  _red_wiring 's#^      SHARD_INDEX: .*#      SHARD_INDEX: ${{ matrix.shard }}#' "bats.env.SHARD_INDEX is"
  _red_wiring 's#^      SHARD_COUNT: .*#      SHARD_COUNT: 4#' "bats.env.SHARD_COUNT is"
  _red_wiring 's#^        shard: \[0, 1, 2, 3\]$#        shard: [0, 1, 2]#' "bats.strategy.matrix is"
  _red_wiring 's#actions/checkout@[0-9a-f]\{40\}#actions/checkout@v4#' "uses actions/checkout@v4"
  _red_wiring 's#bash scripts/ci/shard.sh --check --of "\$SHARD_COUNT"#true#' "runs no shard check"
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
  [[ "$output" == *"holds whitespace"* ]]
  # no tracked .bats file at all
  _fixture "tests/s.bats" tests/notes.txt
  run bash "$FX/scripts/ci/shard.sh" --check --of 2
  echo "$output"
  [ "$status" -eq 65 ]
}
