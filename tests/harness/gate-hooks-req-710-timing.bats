#!/usr/bin/env bats
# @verifies REQ-710
#
# REQ-710 — no governed merge while the runtime, judged at its projection
#           source, does not match the default branch: the cost bounds
#
# Fixture-level coverage of the Phase 3 governance hooks. Each case is a piece
# of hook-contract JSON on stdin and an exit code out: 0 allows the tool call,
# 2 denies it with the reason on stderr.
#
# The REQ-710 tests that assert the hook answers within a bound, split out of
# gate-hooks-req-710.bats (AB#793). The bound is on the hook's CPU time (AB#881):
# CPU time is the hook's own work, which a loaded host does not change, so this
# file runs in the bar's --jobs pool beside the other gate-hooks files. A hook
# that WAITS uses no CPU; the only bound on that is the hang guard, which kills
# the hook's process group at GATE_HOOKS_HANG_S (_killed, asserted 0). (Its
# wall-clock bounds flaked under that load, AB#785, and kept it in the serial
# step until AB#881.)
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
    _timed_hook "$b" "$WORK/dense.json"
    echo "bash=$b cpu=${_cpu_ms}ms elapsed=${_el}s rc=$_rc killed=$_killed"; tail -n 2 "$WORK/t.out"
    [ "$_killed" -eq 0 ] || return 1
    [ "$_cpu_ms" -lt 10000 ] || return 1   # 10 s of CPU: "not quadratic"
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
    _timed_hook "$b" "$WORK/dense.json"
    echo "bash=$b cpu=${_cpu_ms}ms elapsed=${_el}s rc=$_rc killed=$_killed"; tail -n 2 "$WORK/t.out"
    [ "$_killed" -eq 0 ] || return 1
    [ "$_cpu_ms" -lt 10000 ] || return 1   # 10 s of CPU: "not quadratic"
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
    _timed_hook "$b" "$WORK/dense.json"
    echo "bash=$b cpu=${_cpu_ms}ms elapsed=${_el}s rc=$_rc killed=$_killed"
    [ "$_killed" -eq 0 ] || return 1
    [ "$_cpu_ms" -lt 10000 ] || return 1   # 10 s of CPU: "not quadratic"
    [ "$_rc" -eq 0 ] || return 1
    [ ! -s "$WORK/t.out" ] || return 1
  done < <(_bashes)
  [ "$n" -ge 1 ]
}
