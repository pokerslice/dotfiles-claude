#!/usr/bin/env bats
# @verifies REQ-710
#
# REQ-710 — no governed merge while the runtime, judged at its projection
#           source, does not match the default branch: the wall-clock bounds
#
# Fixture-level coverage of the Phase 3 governance hooks. Each case is a piece
# of hook-contract JSON on stdin and an exit code out: 0 allows the tool call,
# 2 denies it with the reason on stderr.
#
# The REQ-710 tests that assert the hook answers within a time bound. They were
# split out of gate-hooks-req-710.bats (AB#793) so the bar can run them in its
# SERIAL step, uncontended, rather than in the --jobs pool beside the other
# gate-hooks files: they flake under parallel load (AB#785).
# DEFERRED: AB#881 — make these bounds load-robust; this file can then rejoin
# the pool (the serial step in scripts/drain/verification-bar.sh names it).
# The shared setup/teardown, fixtures and hook drivers (_timed_hook, _dense_json,
# _bashes, QSPLIT) live in gate-hooks-helpers.bash.

load gate-hooks-helpers

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a command just under 16 KB dense in short words is judged within a bound under every bash" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"           # a stale source
  [ -x /bin/bash ] || echo "# /bin/bash absent: measuring under PATH bash only" >&3
  # One token per byte (`a;a;…`), right at the cap: the densest input the hook
  # still has to judge rather than refuse outright.
  _dense_json 16341 "$QSPLIT" "$SRC" 'a;'
  [ "$(wc -c <"$WORK/cmd" | tr -d ' ')" -le 16384 ]
  local b n=0
  while IFS= read -r b; do
    n=$((n + 1))
    _timed_hook "$b" "$WORK/dense.json" 10
    echo "bash=$b elapsed=${_el}s rc=$_rc killed=$_killed"; tail -n 2 "$WORK/t.out"
    [ "$_killed" -eq 0 ] || return 1
    [ "$_rc" -eq 2 ] || return 1
    grep -q "integrate must run as its own command" "$WORK/t.out" || return 1
  done < <(_bashes)
  [ "$n" -ge 1 ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a command over 16 KB that mentions queue is refused by the cap within a bound under every bash" {
  _harness_fixture
  printf 'local hack\n' >>"$SRC/home/agents/a.md"
  [ -x /bin/bash ] || echo "# /bin/bash absent: measuring under PATH bash only" >&3
  _dense_json 20000 "$QSPLIT" "$SRC"
  local b n=0
  while IFS= read -r b; do
    n=$((n + 1))
    _timed_hook "$b" "$WORK/dense.json" 10
    echo "bash=$b elapsed=${_el}s rc=$_rc killed=$_killed"; tail -n 2 "$WORK/t.out"
    [ "$_killed" -eq 0 ] || return 1
    [ "$_rc" -eq 2 ] || return 1
    grep -q "a command mentioning queue.sh over 16 KB" "$WORK/t.out" || return 1
  done < <(_bashes)
  [ "$n" -ge 1 ]
}

# @falsifies hook:gate-runtime-currency
@test "REQ-710: a 1 MB command without queue passes quickly under every bash" {
  _harness_fixture
  [ -x /bin/bash ] || echo "# /bin/bash absent: measuring under PATH bash only" >&3
  _dense_json 1000000 '; echo done' "$SRC"
  local b n=0
  while IFS= read -r b; do
    n=$((n + 1))
    _timed_hook "$b" "$WORK/dense.json" 10
    echo "bash=$b elapsed=${_el}s rc=$_rc killed=$_killed"
    [ "$_killed" -eq 0 ] || return 1
    [ "$_rc" -eq 0 ] || return 1
    [ ! -s "$WORK/t.out" ] || return 1
  done < <(_bashes)
  [ "$n" -ge 1 ]
}
