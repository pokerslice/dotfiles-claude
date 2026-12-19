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
#       do, and exit 1 unless together they print every tracked .bats file under
#       tests/ exactly once, with all the serial files in one shard. Prints each
#       shard's estimated seconds.
#   bash scripts/ci/shard.sh --needs RESULT...
#       The `quality` verdict: exit 0 only when at least one RESULT is given and
#       every one is exactly `success`. `failure`, `cancelled`, `skipped` or
#       anything else is red (GitHub reads a skipped required check as passing,
#       so a skipped need must not be).
#
# The file set is `git ls-files` under tests/ (allowlist polarity: what is
# tracked is what runs). The serial-sensitive files come only from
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
# Exit codes: 0 ok; 1 a --check or --needs failure; 64 usage; 65 bad input (no
# tracked .bats file, git or the serial list unreadable, a serial file not
# tracked, a path holding whitespace, a malformed or duplicated timing row).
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

# _tracked — every tracked .bats file under tests/, C-sorted.
_tracked() {
  local out
  out="$(git -C "$ROOT" -c core.quotepath=off ls-files -- tests)" \
    || _die 65 "git ls-files failed in $ROOT"
  printf '%s\n' "$out" | LC_ALL=C awk '/\.bats$/' | LC_ALL=C sort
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
  f="$(printf '%s\n' "$files" | LC_ALL=C awk '/[[:space:]]/ { print; exit }')" || exit "$?"
  [ -z "$f" ] || _die 65 "a .bats path holds whitespace (CI word-splits the list): '$f'"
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
# against the tracked set.
_check() {
  local n="$1" i got s want serial holders=0 bad=0 out
  want="$(_tracked)" || exit "$?"
  [ -n "$want" ] || _die 65 "no tracked .bats file under tests/ in $ROOT"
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
    echo "FAIL: the $n shards do not run every tracked .bats file under tests/ exactly once"
    echo "never run:"
    LC_ALL=C comm -23 <(printf '%s\n' "$want") <(printf '%s\n' "$got" | uniq)
    echo "run twice:"
    printf '%s\n' "$got" | uniq -d
    echo "not a tracked .bats file under tests/:"
    LC_ALL=C comm -13 <(printf '%s\n' "$want") <(printf '%s\n' "$got" | uniq)
    bad=1
  fi
  _summary "$n"
  [ "$bad" -eq 0 ] || return 1
  echo "ok:   $(printf '%s\n' "$want" | awk 'END { print NR }') tracked .bats files, each in exactly one of $n shards; the serial-sensitive files in one"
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

main() {
  local index="" of="" part=all mode=list
  [ "$#" -gt 0 ] || _usage
  if [ "$1" = --needs ]; then
    shift
    _needs "$@"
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
