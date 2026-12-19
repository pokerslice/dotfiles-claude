#!/usr/bin/env bash
#
# shard.sh — split the bats suites across CI's parallel runners by measured
# time, and give the `quality` aggregator its verdict (AB#1097).
#
# ci.yml's `bats` job is a matrix of N runners; each runs the files this script
# assigns to its index. `quality` is the one check the `protect-main` ruleset
# requires, so it is a separate job that needs every other job and passes only
# when each of them did (--needs below).
#
# Usage:
#   bash scripts/ci/shard.sh --index I --of N [--part all|serial|pool] [--timing FILE]
#       Print shard I's .bats files (0 <= I < N), one per line. `serial` prints
#       the serial-sensitive files, in their list order, when shard I holds them
#       and nothing otherwise; `pool` prints the shard's other files, sorted;
#       `all` (the default) prints both, serial first.
#   bash scripts/ci/shard.sh --check --of N [--timing FILE]
#       Run the listing above for every index and part, exactly as the CI steps
#       do, and exit 1 unless together they print every .bats file under tests/
#       exactly once, with all the serial files in one shard. "Every .bats
#       file" is read a second, independent way, `find tests -name '*.bats'`,
#       so a file the tracked listing drops is not also dropped from what it
#       is checked against. Prints each shard's estimated seconds.
#   bash scripts/ci/shard.sh --needs RESULT...
#       The `quality` verdict: exit 0 only when at least one RESULT is given and
#       every one is exactly `success`. `failure`, `cancelled`, `skipped` or
#       anything else is red (GitHub reads a skipped required check as passing,
#       so a skipped need must not be).
#   bash scripts/ci/shard.sh --wiring [CI_YML]
#       Check ci.yml's wiring (default .github/workflows/ci.yml) and that
#       --needs above still judges: exit 1 on a fault, printing one line each.
#       ci.yml's `lint` job (which needs nothing) and `quality` itself run it,
#       so a change that breaks the wiring turns red a job `quality` reads, not
#       only a `bats` shard whose result that wiring might no longer read. See
#       _wiring_rb for what it checks.
#
# The file set is `git ls-files -z` under tests/ (allowlist polarity: what is
# tracked is what runs), read NUL-delimited so git never quotes a path out of
# it. The serial-sensitive files come only from
# `scripts/drain/verification-bar.sh bats-serial-files` (AB#962's one list);
# they all go to one shard, whose serial step runs them before its pool.
#
# Assignment: greedy longest-first packing over the timing table
# (tests/bar-timing.tsv, `<seconds> <tests> <path>` rows): each item, heaviest
# first (ties by path), goes to the shard with the least load so far (ties to
# the lowest index). A tracked file the table does not list weighs the median of
# the listed ones; a listed file that is no longer tracked is ignored. So a stale
# or partial table can only worsen the balance, never drop or repeat a file.
# The serial files are one item weighing their sum times POOL_JOBS: they run
# alone, one at a time, while every other file shares POOL_JOBS cores. Seconds
# are rounded to whole milliseconds so every runner sums the same integers.
#
# Exit codes: 0 ok; 1 a --check, --needs or --wiring failure; 64 usage; 65 bad
# input (no tracked .bats file, git or the serial list unreadable, a serial file
# not tracked, a tracked path naming .bats that holds a character outside
# [A-Za-z0-9._/-], a malformed or duplicated timing row, find unable to list
# tests/, no ruby or no ci.yml file for --wiring; a ci.yml that does not parse
# is a --wiring failure, 1).
set -euo pipefail
# bash clears -e inside a command substitution (outside POSIX mode; bash 3.2
# has no inherit_errexit), so every `x="$(f)"` below carries its own
# `|| exit "$?"`: without it a bad timing table would be read as an empty one.

ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
TIMING="${ROOT}/tests/bar-timing.tsv"
# The cores each pool shares: the ubuntu-24.04 hosted runner's nproc. A constant,
# not the runner's own count, so every runner computes the same assignment.
POOL_JOBS=4

_usage() {
  sed -n 's/^#   //p' "${BASH_SOURCE[0]}" | sed -n '/^bash scripts\/ci\/shard.sh/p' >&2
  exit 64
}

_die() { echo "shard.sh: $2" >&2; exit "$1"; }

# _int <value> <name> — 0 iff <value> is a non-negative decimal integer.
_int() { case "$1" in '' | *[!0-9]*) _die 64 "$2 must be a non-negative integer, got '$1'" ;; esac; }

# _tracked — every tracked .bats file under tests/, C-sorted. Read with -z, so
# git never C-quotes a path (a quoted `"tests/a\"b.bats"` would end in `"` and
# drop out of the `.bats$` filter, from every shard and from --check alike).
# tr turns each newline inside a name into `?` and each NUL into a newline, so
# every record is one line. Then any path naming .bats must be made only of
# [A-Za-z0-9._/-], spelled out, not as ranges, so no locale widens it: the CI
# steps run `bats $files` word-split and globbed, so a space, a quote or a glob
# character (`tests/[c]i.bats` globs to tests/ci.bats) is refused (65), never
# passed on.
_tracked() {
  local out bad
  out="$(git -C "$ROOT" ls-files -z -- tests | tr '\n\000' '?\n')" \
    || _die 65 "git ls-files failed in $ROOT"
  bad="$(printf '%s\n' "$out" | LC_ALL=C awk \
    -v safe='^[ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789._/-]+$' \
    '/\.bats/ && $0 !~ safe { print; exit }')" || exit "$?"
  [ -z "$bad" ] || _die 65 "a tracked .bats path holds a character outside [A-Za-z0-9._/-] (CI word-splits and globs the list): '$bad'"
  printf '%s\n' "$out" | LC_ALL=C awk '/\.bats$/' | LC_ALL=C sort
}

# _ondisk — every .bats file under tests/ as find sees it, C-sorted: --check's
# independent reading of the set the shards must cover.
_ondisk() {
  (cd "$ROOT" && find tests -name '*.bats' | LC_ALL=C sort) \
    || _die 65 "find tests -name '*.bats' failed in $ROOT"
}

# _serial — the serial-sensitive files, in the bar's order.
_serial() {
  local out
  out="$(bash "${ROOT}/scripts/drain/verification-bar.sh" bats-serial-files)" \
    || _die 65 "verification-bar.sh bats-serial-files failed"
  [ -n "$out" ] || _die 65 "verification-bar.sh bats-serial-files printed nothing"
  printf '%s\n' "$out"
}

# _timing <file> — the table's rows as `<path>\t<ms>`; 65 on a malformed or
# duplicated row. `#` lines and blank lines are comments.
_timing() {
  [ -f "$1" ] || _die 65 "no timing table at $1"
  LC_ALL=C awk '
    /^[[:space:]]*(#|$)/ { next }
    NF != 3 || $1 !~ /^[0-9]+(\.[0-9]+)?$/ || $2 !~ /^[0-9]+$/ || $3 !~ /\.bats$/ {
      printf "line %d is not <seconds> <tests> <path.bats>: %s\n", NR, $0 > "/dev/stderr"; bad = 1; exit }
    seen[$3]++ { printf "line %d lists %s again\n", NR, $3 > "/dev/stderr"; bad = 1; exit }
    { printf "%s\t%d\n", $3, int($1 * 1000 + 0.5) }
    END { exit bad }' "$1" || _die 65 "malformed timing table $1"
}

# _assign <n> — one `<shard>\t<kind>\t<path>` line per tracked file (kind
# serial or pool), serial files in their list order; then one
# `#\t<shard>\t<serial ms>\t<pool ms>\t<files>` line per shard.
_assign() {
  local n="$1" files serial rows f
  files="$(_tracked)" || exit "$?"
  [ -n "$files" ] || _die 65 "no tracked .bats file under tests/ in $ROOT"
  serial="$(_serial)" || exit "$?"
  rows="$(_timing "$TIMING")" || exit "$?"
  f="$({
    printf '%s\n' "$files" | awk '{ print "F\t" $0 }'
    printf '%s\n' "$serial" | awk '{ print "S\t" $0 }'
  } | LC_ALL=C awk -F '\t' '$1 == "F" { t[$2] = 1; next } !($2 in t) { print $2; exit }')" || exit "$?"
  [ -z "$f" ] || _die 65 "serial file is not a tracked .bats file under tests/: $f"
  {
    printf '%s\n' "$rows" | awk 'NF { print "T\t" $0 }'
    printf '%s\n' "$serial" | awk '{ print "S\t" $0 }'
    printf '%s\n' "$files" | awk '{ print "F\t" $0 }'
  } | LC_ALL=C awk -F '\t' -v n="$n" -v jobs="$POOL_JOBS" '
    $1 == "T" { t[$2] = $3 + 0; next }
    $1 == "S" { if (!($2 in ser)) { ser[$2] = ++ns; sl[ns] = $2 }; next }
    $1 == "F" { fl[++nf] = $2; next }
    END {
      n += 0; jobs += 0
      # median of the listed weights of tracked files (1 ms when none is listed)
      nv = 0
      for (i = 1; i <= nf; i++) if (fl[i] in t) v[++nv] = t[fl[i]]
      for (i = 2; i <= nv; i++) { x = v[i]; for (j = i - 1; j >= 1 && v[j] > x; j--) v[j + 1] = v[j]; v[j + 1] = x }
      if (nv == 0) med = 1
      else if (nv % 2) med = v[(nv + 1) / 2]
      else med = int((v[nv / 2] + v[nv / 2 + 1]) / 2)
      for (i = 1; i <= nf; i++) w[fl[i]] = (fl[i] in t) ? t[fl[i]] : med
      # items: the serial group, then every other tracked file
      ni = 0; sw = 0
      for (i = 1; i <= ns; i++) sw += w[sl[i]]
      it[++ni] = ""; iw[ni] = sw * jobs
      for (i = 1; i <= nf; i++) if (!(fl[i] in ser)) { it[++ni] = fl[i]; iw[ni] = w[fl[i]] }
      # heaviest first, ties by path (the serial group, "", sorts first)
      for (i = 2; i <= ni; i++) {
        x = it[i]; y = iw[i]
        for (j = i - 1; j >= 1 && (iw[j] < y || (iw[j] == y && it[j] > x)); j--) { it[j + 1] = it[j]; iw[j + 1] = iw[j] }
        it[j + 1] = x; iw[j + 1] = y
      }
      for (k = 0; k < n; k++) { load[k] = 0; sms[k] = 0; pms[k] = 0; cnt[k] = 0 }
      for (i = 1; i <= ni; i++) {
        b = 0
        for (k = 1; k < n; k++) if (load[k] < load[b]) b = k
        load[b] += iw[i]
        if (it[i] == "") {
          for (s = 1; s <= ns; s++) print b "\tserial\t" sl[s]
          sms[b] += sw; cnt[b] += ns
        } else {
          print b "\tpool\t" it[i]
          pms[b] += iw[i]; cnt[b]++
        }
      }
      for (k = 0; k < n; k++) print "#\t" k "\t" sms[k] "\t" pms[k] "\t" cnt[k]
    }'
}

# _list <index> <n> <part> — shard <index>'s files of <part>.
_list() {
  local i="$1" n="$2" part="$3" a
  a="$(_assign "$n")" || exit "$?"
  case "$part" in
    serial | all) printf '%s\n' "$a" | LC_ALL=C awk -F '\t' -v i="$i" '$1 == i "" && $2 == "serial" { print $3 }' ;;
  esac
  case "$part" in
    pool | all) printf '%s\n' "$a" | LC_ALL=C awk -F '\t' -v i="$i" '$1 == i "" && $2 == "pool" { print $3 }' | LC_ALL=C sort ;;
  esac
}

# _summary <n> — one line per shard: its files and estimated seconds (the
# serial files' time plus the pool's time over POOL_JOBS cores).
_summary() {
  _assign "$1" | LC_ALL=C awk -F '\t' -v jobs="$POOL_JOBS" -v n="$1" '$1 == "#" {
    printf "shard %d/%d: %3d files, serial %7.1fs + pool %8.1fs / %d jobs = est %7.1fs\n",
      $2, n, $5, $3 / 1000, $4 / 1000, jobs, ($3 + $4 / jobs) / 1000 }'
}

# _check <n> — every index's serial and pool listing, as the CI steps read them,
# against the .bats files find sees under tests/. The listings come from
# _tracked; the set they are held to does not, so a file _tracked loses shows
# as never run instead of vanishing from both sides.
_check() {
  local n="$1" i got s want serial holders=0 bad=0 out tracked
  tracked="$(_tracked)" || exit "$?"
  [ -n "$tracked" ] || _die 65 "no tracked .bats file under tests/ in $ROOT"
  want="$(_ondisk)" || exit "$?"
  serial="$(_serial)" || exit "$?"
  got=""
  i=0
  while [ "$i" -lt "$n" ]; do
    s="$(_list "$i" "$n" serial)" || exit "$?"
    if [ -n "$s" ]; then
      holders=$((holders + 1))
      if [ "$s" != "$serial" ]; then
        echo "FAIL: shard $i/$n's serial step would run:"; printf '%s\n' "$s"
        echo "but verification-bar.sh bats-serial-files is:"; printf '%s\n' "$serial"
        bad=1
      fi
      got="${got}${s}"$'\n'
    fi
    out="$(_list "$i" "$n" pool)" || exit "$?"
    [ -z "$out" ] || got="${got}${out}"$'\n'
    i=$((i + 1))
  done
  if [ "$holders" -ne 1 ]; then
    echo "FAIL: $holders shards hold the serial-sensitive files, want exactly 1"
    bad=1
  fi
  got="$(printf '%s' "$got" | LC_ALL=C sort)"
  if [ "$got" != "$want" ]; then
    echo "FAIL: the $n shards do not run every .bats file under tests/ (find tests -name '*.bats') exactly once"
    echo "never run:"
    LC_ALL=C comm -23 <(printf '%s\n' "$want") <(printf '%s\n' "$got" | uniq)
    echo "run twice:"
    printf '%s\n' "$got" | uniq -d
    echo "not a .bats file find sees under tests/:"
    LC_ALL=C comm -13 <(printf '%s\n' "$want") <(printf '%s\n' "$got" | uniq)
    bad=1
  fi
  _summary "$n"
  [ "$bad" -eq 0 ] || return 1
  echo "ok:   $(printf '%s\n' "$want" | awk 'END { print NR }') .bats files under tests/, each in exactly one of $n shards; the serial-sensitive files in one"
}

# _needs <result>... — the aggregator's verdict.
_needs() {
  local r i=0 bad=0
  if [ "$#" -eq 0 ]; then
    echo "FAIL: no needed-job result to judge (refusing a vacuous pass)"
    return 1
  fi
  for r in "$@"; do
    i=$((i + 1))
    if [ "$r" = success ]; then
      echo "ok:   need $i: success"
    else
      echo "FAIL: need $i: ${r:-<empty>} (only success passes)"
      bad=1
    fi
  done
  return "$bad"
}

# _wiring_rb — the ci.yml wiring check, run as `ruby -ryaml -e "$(_wiring_rb)"
# <ci.yml>`; prints one line per fault and exits 1 if there is any. It checks:
# - ci.yml is exactly one YAML document with no duplicate key and no merge key
#   (`<<`), each of which ruby reads silently (the first document; the last of
#   two keys; the merged keys), so ruby never checks a different workflow from
#   the one GitHub reads (what GitHub does with each is not verified here, so
#   all three are refused);
# - the workflow sets only name, on, permissions and jobs; it reads contents
#   only; it triggers on exactly pull_request and workflow_call, with no
#   filter, type or input on either, whether `on` is a string, a list or a
#   mapping (so never on pull_request_target);
# - the jobs are exactly lint, bats and quality, each on runs-on ubuntu-24.04
#   and setting only its own keys (JOB_KEYS): no job `name` (protect-main
#   requires the check by that name, so `name: quality` on lint would answer
#   for quality), no container, no reusable workflow, no permissions;
# - every job's steps are exactly the steps pinned below (STEPS), in order and
#   with no key but a step name besides: the one actions/checkout (CHECKOUT,
#   this check's one copy of its full sha) with no `with:` but
#   `fetch-depth: 0` (a `ref:` or `repository:` would have every pinned step,
#   this check included, run on another tree), and run steps whose text is
#   exactly as written here. So no step can write GITHUB_ENV or GITHUB_PATH
#   and change what a later pinned step runs (a SHARD_INDEX=0 would have every
#   leg run shard 0; a BASH_ENV or a stub bats first on PATH would run anything
#   under the pinned text): only the pinned bats install writes GITHUB_PATH,
#   putting the bats it verified first. Changing a step in ci.yml means
#   changing it here too; --wiring names the step that differs;
# - and, each with its own message: `quality` needs every other job, runs
#   `if: always()`, runs this check and then the verdict, which reads
#   `join(needs.*.result, ' ')`; no other job has `needs` or an `if:`; no job
#   or step has `continue-on-error`, `defaults`, a step `if:`, `shell:` or
#   `working-directory`; nothing sets `env` but `bats` (exactly SHARD_INDEX and
#   SHARD_COUNT, Actions' own strategy numbers) and the verdict step (exactly
#   NEEDS_RESULTS); `lint` runs this check; `bats` is a fail-fast-off matrix of
#   4 shards with no other strategy key, runs the shard check before its first
#   suite, and runs exactly the serial step and the pool step
#   (verification-bar.bats runs them; this pins them from a job that does not
#   depend on their result).
# Unenforced: code a pinned step runs from the tree (the suites,
# verification-bar.sh, lint-shell.sh) can still write GITHUB_ENV or
# GITHUB_PATH. That code is in the change's diff, not in ci.yml's wiring, and
# this check does not read it.
_wiring_rb() {
  cat <<'RUBY'
WIRING = "bash scripts/ci/shard.sh --wiring"
CHECKOUT = "actions/checkout@11d5960a326750d5838078e36cf38b85af677262"
RUNNER = "ubuntu-24.04"
TRIGGERS = %w[pull_request workflow_call]
JOB_KEYS = {
  "lint" => %w[runs-on steps],
  "bats" => %w[runs-on strategy env steps],
  "quality" => %w[needs if runs-on steps],
}
FINGERPRINT_RUN = <<~'EOS'
  grep -E '^(PRETTY_NAME|VERSION_ID)=' /etc/os-release || true
  echo "runner image: ${ImageOS:-unknown} ${ImageVersion:-unknown}"
  bash --version | head -1 || true
  mkdir --version | head -1 || true   # GNU coreutils vs uutils
  jq --version || true
EOS
# DEFERRED: AB#1109 (S3, unverified-tool-download)
SHELLCHECK_RUN = <<~'EOS'
  scv="$(sed -n 's/^SHELLCHECK_PINNED="\(.*\)"/\1/p' scripts/lint-shell.sh)"
  test -n "$scv" || { echo "could not read SHELLCHECK_PINNED from scripts/lint-shell.sh" >&2; exit 1; }
  url="https://github.com/koalaman/shellcheck/releases/download/v${scv}/shellcheck-v${scv}.linux.x86_64.tar.xz"
  curl -fsSL "$url" | tar -xJf -
  sudo install "shellcheck-v${scv}/shellcheck" /usr/local/bin/shellcheck
  shellcheck --version
EOS
GITLEAKS_RUN = <<~'EOS'
  ver=8.18.4
  curl -sSfL "https://github.com/gitleaks/gitleaks/releases/download/v${ver}/gitleaks_${ver}_linux_x64.tar.gz" \
    | tar -xz -C /tmp gitleaks
  /tmp/gitleaks detect --source . --config .gitleaks.toml --redact --no-banner
EOS
GITLEAKS_TREE_RUN = "/tmp/gitleaks detect --no-git --source . --config .gitleaks.toml --redact --no-banner"
BATS_RUN = <<~'EOS'
  batsv="$(sed -n 's/^BATS_PINNED="\(.*\)"/\1/p' scripts/lint-shell.sh)"
  batssha="$(sed -n 's/^BATS_PINNED_SHA="\(.*\)"/\1/p' scripts/lint-shell.sh)"
  if [ -z "$batsv" ] || [ -z "$batssha" ]; then
    echo "could not read BATS_PINNED / BATS_PINNED_SHA from scripts/lint-shell.sh" >&2
    exit 1
  fi
  dest="${RUNNER_TEMP}/bats"
  git clone --depth 1 --branch "v${batsv}" https://github.com/bats-core/bats-core.git "$dest"
  got="$(git -C "$dest" rev-parse HEAD)"
  if [ "$got" != "$batssha" ]; then
    echo "bats-core v${batsv} resolved to ${got}, expected ${batssha} (tag moved?)" >&2
    exit 1
  fi
  have="$("$dest/bin/bats" --version)"
  if [ "$have" != "Bats ${batsv}" ]; then
    echo "installed '${have}' != pinned 'Bats ${batsv}'" >&2
    exit 1
  fi
  echo "$dest/bin" >> "$GITHUB_PATH"
EOS
BATS_FINGERPRINT_RUN = <<~'EOS'
  command -v bats || echo "bats: not on PATH"
  bats --version || echo "bats: --version failed"
EOS
PARALLEL_RUN = "sudo apt-get update && sudo apt-get install -y parallel"
SHARD_CHECK_RUN = 'bash scripts/ci/shard.sh --check --of "$SHARD_COUNT"'
SERIAL_RUN = <<~'EOS'
  files="$(bash scripts/ci/shard.sh --index "$SHARD_INDEX" --of "$SHARD_COUNT" --part serial)"
  if [ -z "$files" ]; then
    echo "shard $SHARD_INDEX of $SHARD_COUNT holds no serial-sensitive file"
    exit 0
  fi
  # shellcheck disable=SC2086
  bats $files
EOS
POOL_RUN = <<~'EOS'
  files="$(bash scripts/ci/shard.sh --index "$SHARD_INDEX" --of "$SHARD_COUNT" --part pool)"
  if [ -z "$files" ]; then
    echo "shard $SHARD_INDEX of $SHARD_COUNT holds no pool file"
    exit 0
  fi
  # shellcheck disable=SC2086
  bats --jobs "$(nproc)" --no-parallelize-within-files $files
EOS
VERDICT_RUN = <<~'EOS'
  # shellcheck disable=SC2086
  bash scripts/ci/shard.sh --needs $NEEDS_RESULTS
EOS
VERDICT_ENV = { "NEEDS_RESULTS" => "${{ join(needs.*.result, ' ') }}" }
STEPS = {
  "lint" => [
    { "uses" => CHECKOUT, "with" => { "fetch-depth" => 0 } },
    { "run" => FINGERPRINT_RUN },
    { "run" => WIRING },
    { "run" => SHELLCHECK_RUN },
    { "run" => "bash scripts/lint-shell.sh" },
    { "run" => "bash scripts/validate-config.sh" },
    { "run" => GITLEAKS_RUN },
    { "run" => GITLEAKS_TREE_RUN },
  ],
  "bats" => [
    { "uses" => CHECKOUT, "with" => { "fetch-depth" => 0 } },
    { "run" => FINGERPRINT_RUN },
    { "run" => SHELLCHECK_RUN },
    { "run" => BATS_RUN },
    { "run" => BATS_FINGERPRINT_RUN },
    { "run" => PARALLEL_RUN },
    { "run" => SHARD_CHECK_RUN },
    { "run" => SERIAL_RUN },
    { "run" => POOL_RUN },
  ],
  "quality" => [
    { "uses" => CHECKOUT },
    { "run" => WIRING },
    { "env" => VERDICT_ENV, "run" => VERDICT_RUN },
  ],
}
bad = []
begin
  src = File.read(ARGV[0])
  stream = YAML.parse_stream(src)
  wf = YAML.safe_load(src, aliases: true)
rescue StandardError => e
  puts "#{ARGV[0]}: not readable YAML: #{e.message.lines.first.to_s.strip}"
  exit 1
end
# What ruby would read differently from GitHub: a second document, a key given
# twice, a merge key. A plain key's identity is its YAML 1.1 value, as ruby
# reads it (`on` and `true` are one key).
docs = stream.children
bad << "#{ARGV[0]} holds #{docs.size} YAML documents, want exactly 1" unless docs.size == 1
kid = lambda do |k|
  next [:str, k.value] unless k.plain && k.tag.nil?
  case k.value
  when /\A(yes|true|on)\z/i then [:bool, true]
  when /\A(no|false|off)\z/i then [:bool, false]
  else [:str, k.value]
  end
end
walk = lambda do |n, path|
  if n.is_a?(Psych::Nodes::Mapping)
    seen = {}
    n.children.each_slice(2) do |k, v|
      if !k.is_a?(Psych::Nodes::Scalar)
        bad << "#{path}: a #{k.class.name.split("::").last} key, want a scalar"
      elsif k.value == "<<"
        bad << "#{path}: a merge key (<<); write the keys out"
      else
        id = kid.call(k)
        bad << "#{path}: key #{k.value} appears twice" if seen[id]
        seen[id] = true
      end
      walk.call(v, "#{path}.#{k.is_a?(Psych::Nodes::Scalar) ? k.value : "?"}")
    end
  elsif n.is_a?(Psych::Nodes::Node) && n.children
    n.children.each_with_index { |c, i| walk.call(c, "#{path}[#{i}]") }
  end
end
docs.each_with_index { |d, i| walk.call(d.root, "document #{i}") }
jobs = wf.is_a?(Hash) ? wf["jobs"] : nil
unless jobs.is_a?(Hash) && !jobs.empty? && jobs.values.all? { |j| j.is_a?(Hash) }
  puts bad
  puts "jobs is #{jobs.inspect}, want a mapping of job mappings"
  exit 1
end
lab = ->(s) { (s["name"] || s["uses"] || s["run"].to_s.lines.first.to_s.strip).to_s }
top = wf.keys - ["name", "on", true, "permissions", "jobs"]
bad << "workflow sets #{top.map(&:to_s).join(", ")}; it may set only name, on, permissions and jobs" unless top.empty?
bad << "jobs are #{jobs.keys.map(&:to_s).sort.join(", ")}; want exactly #{JOB_KEYS.keys.sort.join(", ")}" unless jobs.keys.all? { |k| k.is_a?(String) } && jobs.keys.sort == JOB_KEYS.keys.sort
others = jobs.keys - ["quality"]
q = jobs["quality"] || {}
needs = Array(q["needs"]).map(&:to_s).sort
bad << "quality.needs is #{needs.inspect}, want every other job #{others.map(&:to_s).sort.inspect}" unless needs == others.map(&:to_s).sort && !others.empty?
bad << "quality.if is #{q["if"].inspect}, want always()" unless q["if"].to_s.strip == "always()"
qruns = Array(q["steps"]).select { |s| s.is_a?(Hash) && s.key?("run") }
bad << "quality's run steps are #{qruns.map { |s| s["run"] }.inspect}, want `#{WIRING}` then the verdict" unless qruns.size == 2 && qruns[0]["run"].to_s.strip == WIRING && qruns[1]["run"] == VERDICT_RUN
qenv = qruns.map { |s| s["env"] }
bad << "quality's step env is #{qenv.inspect}, want only the verdict's NEEDS_RESULTS" unless qenv == [nil, VERDICT_ENV]
bad << "workflow sets defaults #{wf["defaults"].inspect}" if wf.key?("defaults")
bad << "workflow sets env #{wf["env"].inspect}; only bats.env and the verdict step may set env" if wf.key?("env")
jobs.each do |id, j|
  if JOB_KEYS.key?(id)
    extra = j.keys - JOB_KEYS[id]
    bad << "jobs.#{id} sets #{extra.map(&:to_s).join(", ")}; #{id} may set only #{JOB_KEYS[id].join(", ")}" unless extra.empty?
  end
  bad << "jobs.#{id}.runs-on is #{j["runs-on"].inspect}, want #{RUNNER}" unless j["runs-on"] == RUNNER
  bad << "jobs.#{id}.continue-on-error is #{j["continue-on-error"].inspect}" if j.key?("continue-on-error")
  bad << "jobs.#{id} sets defaults #{j["defaults"].inspect}" if j.key?("defaults")
  bad << "jobs.#{id} sets its own permissions" if j.key?("permissions")
  bad << "jobs.#{id} sets env #{j["env"].inspect}; only bats.env and the verdict step may set env" if j.key?("env") && id != "bats"
  if id != "quality"
    bad << "jobs.#{id}.if is #{j["if"].inspect}; only quality may carry an if" if j.key?("if")
    bad << "jobs.#{id}.needs is #{j["needs"].inspect}; only quality may need a job" if j.key?("needs")
  end
  Array(j["steps"]).each_with_index do |s, i|
    unless s.is_a?(Hash)
      bad << "jobs.#{id}.steps[#{i}] is #{s.inspect}, not a step mapping"
      next
    end
    %w[if continue-on-error shell working-directory].each do |k|
      bad << "jobs.#{id}.steps[#{i}] (#{lab.call(s)}) sets #{k}: #{s[k].inspect}" if s.key?(k)
    end
    if s.key?("env") && !(id == "quality" && s["run"] == VERDICT_RUN)
      bad << "jobs.#{id}.steps[#{i}] (#{lab.call(s)}) sets env: #{s["env"].inspect}; only bats.env and the verdict step may set env"
    end
    if s.key?("uses") && s["uses"] != CHECKOUT
      bad << "jobs.#{id} uses #{s["uses"]}, want #{CHECKOUT}"
    end
    if s.key?("with") && s["with"] != { "fetch-depth" => 0 }
      bad << "jobs.#{id}.steps[#{i}] (#{lab.call(s)}) sets with: #{s["with"].inspect}; want none, or only fetch-depth: 0"
    end
  end
  want = STEPS[id]
  next unless want
  got = j["steps"]
  unless got.is_a?(Array)
    bad << "jobs.#{id}.steps is not a list of steps"
    next
  end
  bad << "jobs.#{id} has #{got.size} steps; scripts/ci/shard.sh pins #{want.size}" unless got.size == want.size
  got.each_with_index do |s, i|
    next unless s.is_a?(Hash)
    bad << "jobs.#{id}.steps[#{i}] has a name that is not a string" if s.key?("name") && !s["name"].is_a?(String)
    next if s.reject { |k, _| k == "name" } == want[i]
    bad << "jobs.#{id}.steps[#{i}] (#{lab.call(s)}) is not step #{i} of jobs.#{id} as pinned in scripts/ci/shard.sh"
  end
end
l = jobs["lint"] || {}
bad << "jobs.lint does not run `#{WIRING}`" unless Array(l["steps"]).any? { |s| s.is_a?(Hash) && s["run"].to_s.strip == WIRING }
b = jobs["bats"] || {}
st = b["strategy"].is_a?(Hash) ? b["strategy"] : {}
bad << "bats.strategy.fail-fast is #{st["fail-fast"].inspect}, want false" unless st["fail-fast"] == false
m = st["matrix"]
bad << "bats.strategy.matrix is #{m.inspect}, want shard: [0, 1, 2, 3]" unless m == { "shard" => [0, 1, 2, 3] }
bad << "bats.strategy sets #{(st.keys - %w[fail-fast matrix]).map(&:to_s).join(", ")}; want only fail-fast and matrix" unless (st.keys - %w[fail-fast matrix]).empty?
env = b["env"].is_a?(Hash) ? b["env"] : {}
bad << "bats.env.SHARD_INDEX is #{env["SHARD_INDEX"].inspect}" unless env["SHARD_INDEX"] == "${{ strategy.job-index }}"
bad << "bats.env.SHARD_COUNT is #{env["SHARD_COUNT"].inspect}" unless env["SHARD_COUNT"] == "${{ strategy.job-total }}"
bad << "bats.env also sets #{(env.keys - %w[SHARD_INDEX SHARD_COUNT]).inspect}; want only SHARD_INDEX and SHARD_COUNT" unless (env.keys - %w[SHARD_INDEX SHARD_COUNT]).empty?
steps = Array(b["steps"])
chk = steps.index { |s| s.is_a?(Hash) && s["run"].to_s.strip == SHARD_CHECK_RUN }
suites = steps.each_index.select { |i| steps[i].is_a?(Hash) && steps[i]["run"].to_s.lines.any? { |l| l =~ /\A\s*bats\s+(?!--version)/ } }
bad << "bats runs no shard check before its first suite (check #{chk.inspect}, suites #{suites.inspect})" unless chk && !suites.empty? && chk < suites[0]
bad << "bats' suite steps are not exactly the serial step then the pool step as written in scripts/ci/shard.sh" unless suites.map { |i| steps[i]["run"] } == [SERIAL_RUN, POOL_RUN]
bad << "permissions is #{wf["permissions"].inspect}, want contents: read" unless wf["permissions"] == { "contents" => "read" }
onk = wf.keys.select { |k| k == "on" || k == true }
on = onk.size == 1 ? wf[onk[0]] : nil
trig = case on
       when String then [on]
       when Array then on
       when Hash then on.keys
       end
if onk.size != 1
  bad << "the workflow has #{onk.size} `on` keys, want 1"
elsif !trig.is_a?(Array) || !trig.all? { |t| t.is_a?(String) } || trig.sort != TRIGGERS
  bad << "runs on pull_request_target" if trig.is_a?(Array) && trig.include?("pull_request_target")
  bad << "on: triggers #{trig.inspect}, want exactly #{TRIGGERS.join(" and ")}"
elsif on.is_a?(Hash) && !on.values.all?(&:nil?)
  bad << "on: sets #{on.reject { |_, v| v.nil? }.keys.join(", ")} with a filter, type or input; want #{TRIGGERS.join(" and ")} with none"
end
puts bad
exit(bad.empty? ? 0 : 1)
RUBY
}

# _wiring [ci.yml] — the --wiring mode: ci.yml's wiring (_wiring_rb), then the
# verdict through this script's own --needs, as quality's step calls it: green
# on all-success, red on any other result in either position or on none.
_wiring() {
  local yml="${1:-${ROOT}/.github/workflows/ci.yml}" bad=0 r
  command -v ruby >/dev/null 2>&1 || _die 65 "ruby is required to parse $yml"
  [ -f "$yml" ] || _die 65 "no ci.yml at $yml"
  ruby -ryaml -e "$(_wiring_rb)" "$yml" || bad=1
  if ! bash "${BASH_SOURCE[0]}" --needs success success >/dev/null; then
    echo "--needs is red on: success success"
    bad=1
  fi
  for r in failure cancelled skipped Success ""; do
    if bash "${BASH_SOURCE[0]}" --needs success "$r" >/dev/null; then
      echo "--needs is green on: success ${r:-<empty>}"
      bad=1
    fi
    if bash "${BASH_SOURCE[0]}" --needs "$r" success >/dev/null; then
      echo "--needs is green on: ${r:-<empty>} success"
      bad=1
    fi
  done
  if bash "${BASH_SOURCE[0]}" --needs >/dev/null; then
    echo "--needs is green on no result"
    bad=1
  fi
  [ "$bad" -eq 0 ] || return 1
  echo "ok:   $yml is wired; --needs passes only all-success"
}

main() {
  local index="" of="" part=all mode=list
  [ "$#" -gt 0 ] || _usage
  if [ "$1" = --needs ]; then
    shift
    _needs "$@"
    return
  fi
  if [ "$1" = --wiring ]; then
    [ "$#" -le 2 ] || _usage
    _wiring "${2:-}"
    return
  fi
  while [ "$#" -gt 0 ]; do
    case "$1" in
      --index) [ "$#" -ge 2 ] || _usage; index="$2"; shift 2 ;;
      --of) [ "$#" -ge 2 ] || _usage; of="$2"; shift 2 ;;
      --part) [ "$#" -ge 2 ] || _usage; part="$2"; shift 2 ;;
      --timing) [ "$#" -ge 2 ] || _usage; TIMING="$2"; shift 2 ;;
      --check) mode=check; shift ;;
      *) _usage ;;
    esac
  done
  [ -n "$of" ] || _usage
  _int "$of" --of; of=$((10#$of))
  [ "$of" -ge 1 ] || _die 64 "--of must be at least 1"
  case "$part" in all | serial | pool) ;; *) _die 64 "--part must be all, serial or pool, got '$part'" ;; esac
  if [ "$mode" = check ]; then
    [ -z "$index" ] || _usage
    _check "$of"
    return
  fi
  [ -n "$index" ] || _usage
  _int "$index" --index; index=$((10#$index))
  [ "$index" -lt "$of" ] || _die 64 "--index $index is not below --of $of"
  _list "$index" "$of" "$part"
}

main "$@"
