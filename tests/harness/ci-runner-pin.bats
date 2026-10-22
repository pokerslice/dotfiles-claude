#!/usr/bin/env bats
# Every GitHub Actions `runs-on:` must name a VERSIONED runner image. AB#774:
# `ubuntu-latest` silently rolled forward to ubuntu-26.04, whose uutils
# coreutils `mkdir` exits 0 on a lost EEXIST race -- the mock board lock stopped
# being exclusive and every PR went red with nothing in the diff to blame. #169
# pinned ubuntu-24.04, but nothing guarded the pin; AB#778 (move to 26.04) must
# RE-pin to the next versioned image, not unpin back to a floating label.
#
# The same file proves ci.yml prints a toolchain fingerprint before anything
# else runs: AB#774 was first misdiagnosed as bash 5.3 by reading the runner
# provisioner's version instead of the image's, so the log must say outright
# which OS image, bash, coreutils flavour, bats and jq a run actually got.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
WORKFLOWS="${REPO_ROOT}/.github/workflows"
CI_YML="${WORKFLOWS}/ci.yml"

# _check_runner_pins <dir> — scan every *.yml/*.yaml in <dir>. Each `runs-on:`
# scalar (plain or quoted, trailing comment ignored) must be ubuntu-NN.NN,
# macos-NN or windows-NNNN. `*-latest`, `${{ ... }}` expressions, flow/block
# list and mapping forms (`[..]`, or nothing after the colon) and any other
# label are offenders, printed as `file:line: runs-on: <value>`. Exit 1 on any
# offender, and also when no `runs-on:` line exists at all -- a scan that saw
# nothing must not pass.
_check_runner_pins() {
  local dir="$1" f n line val count=0 bad=0
  local re='^(ubuntu-[0-9]{2}\.[0-9]{2}|macos-[0-9]{2}|windows-[0-9]{4})$'
  for f in "$dir"/*.yml "$dir"/*.yaml; do
    [ -f "$f" ] || continue
    while IFS= read -r line; do
      n="${line%%:*}"
      val="${line#*:}"
      val="${val#*runs-on:}"
      val="$(printf '%s' "$val" | sed -E 's/[[:space:]]+#.*$//; s/^[[:space:]]+//; s/[[:space:]]+$//')"
      case "$val" in
        \"*\") val="${val#\"}"; val="${val%\"}" ;;
        \'*\') val="${val#\'}"; val="${val%\'}" ;;
      esac
      count=$((count + 1))
      if ! [[ "$val" =~ $re ]]; then
        echo "${f}:${n}: runs-on: ${val:-<list/mapping form>} is not a versioned runner image"
        bad=1
      fi
    done < <(grep -nE '^[[:space:]]*(-[[:space:]]+)?runs-on:' "$f")
  done
  if [ "$count" -eq 0 ]; then
    echo "no runs-on: lines found under ${dir} (refusing a vacuous pass)"
    return 1
  fi
  return "$bad"
}

# _step_block <file> <step name> — print the lines of the named step, from its
# `- name:` line up to (not including) the next step at the same indent.
_step_block() {
  awk -v want="- name: $2" '
    !inside && index($0, want) && $0 ~ /^[[:space:]]*- name:/ {
      inside = 1; ind = index($0, "-"); print; next
    }
    inside {
      if ($0 ~ /^[[:space:]]*- / && index($0, "-") == ind) exit
      if ($0 ~ /^[^[:space:]#]/) exit
      print
    }' "$1"
}

setup() {
  FIX="${BATS_TEST_TMPDIR}/workflows"
  mkdir -p "$FIX"
}

@test "runner-pin: every real workflow pins a versioned runner image" {
  run _check_runner_pins "$WORKFLOWS"
  echo "$output"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "runner-pin: runs-on: ubuntu-latest fails, naming file and line" {
  printf 'name: x\njobs:\n  a:\n    runs-on: ubuntu-24.04\n  b:\n    runs-on: ubuntu-latest\n' >"$FIX/float.yml"
  run _check_runner_pins "$FIX"
  [ "$status" -ne 0 ]
  [[ "$output" == *"${FIX}/float.yml:6: runs-on: ubuntu-latest"* ]]
  # the pinned job on line 4 is not reported
  [[ "$output" != *"float.yml:4:"* ]]
}

@test "runner-pin: quoted and commented pinned values pass" {
  printf 'jobs:\n  a:\n    runs-on: "ubuntu-24.04"\n  b:\n    runs-on: '"'"'macos-15'"'"'   # arm\n  c:\n    runs-on: windows-2022\n' >"$FIX/ok.yaml"
  run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -eq 0 ]
}

@test "runner-pin: quoted floating labels, expressions, lists and unknown labels all fail" {
  cat >"$FIX/bad.yml" <<'EOF'
jobs:
  a:
    runs-on: "macos-latest"
  b:
    runs-on: ${{ matrix.os }}
  c:
    runs-on: [self-hosted, linux]
  d:
    runs-on:
      - ubuntu-24.04
  e:
    runs-on: self-hosted
  f:
    runs-on: ubuntu-24.04-arm
EOF
  run _check_runner_pins "$FIX"
  [ "$status" -ne 0 ]
  [[ "$output" == *"bad.yml:3: runs-on: macos-latest"* ]]
  [[ "$output" == *"bad.yml:5: runs-on: \${{ matrix.os }}"* ]]
  [[ "$output" == *"bad.yml:7: runs-on: [self-hosted, linux]"* ]]
  [[ "$output" == *"bad.yml:9: runs-on: <list/mapping form>"* ]]
  [[ "$output" == *"bad.yml:12: runs-on: self-hosted"* ]]
  [[ "$output" == *"bad.yml:14: runs-on: ubuntu-24.04-arm"* ]]
}

@test "runner-pin: a workflow dir with no runs-on lines fails (no vacuous pass)" {
  printf 'name: x\non: push\n# runs-on: ubuntu-24.04 (comment only)\n' >"$FIX/none.yml"
  run _check_runner_pins "$FIX"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no runs-on: lines found"* ]]
  run _check_runner_pins "${BATS_TEST_TMPDIR}/does-not-exist"
  [ "$status" -ne 0 ]
}

@test "toolchain fingerprint: ci.yml quality job runs it as the step right after checkout" {
  # The quality job's step headers, in order: checkout first, fingerprint second.
  run awk '
    /^  quality:/ { q = 1; next }
    q && /^  [^[:space:]#]/ { exit }
    q && /^      - (name|uses):/ { print }' "$CI_YML"
  [ "$status" -eq 0 ]
  first="$(printf '%s\n' "$output" | sed -n 1p)"
  second="$(printf '%s\n' "$output" | sed -n 2p)"
  [[ "$first" == *"uses: actions/checkout@"* ]]
  [ "$second" = "      - name: Toolchain fingerprint" ]
  # exactly one such step in the file
  [ "$(grep -c -- '- name: Toolchain fingerprint$' "$CI_YML")" -eq 1 ]
}

@test "toolchain fingerprint: prints OS image, bash, coreutils flavour, jq, bats and cannot fail" {
  run _step_block "$CI_YML" "Toolchain fingerprint"
  [ "$status" -eq 0 ]
  block="$output"
  [ -n "$block" ]
  [[ "$block" == *"/etc/os-release"* ]]
  [[ "$block" == *"PRETTY_NAME"* ]]
  [[ "$block" == *"VERSION_ID"* ]]
  [[ "$block" == *"bash --version"* ]]
  [[ "$block" == *"mkdir --version"* ]]
  [[ "$block" == *"jq --version"* ]]
  [[ "$block" == *"bats --version"* ]]
  # every command line of the run script is guarded so a missing probe cannot
  # turn the job red: it ends in `|| true` / `|| echo ...`, or is a bare echo.
  cmds="$(printf '%s\n' "$block" | sed -n '/run: |/,$p' | sed 1d \
    | sed -E 's/^[[:space:]]+//; s/[[:space:]]+#.*$//' | grep -vE '^(#|$)')"
  [ -n "$cmds" ]
  unguarded="$(printf '%s\n' "$cmds" | grep -vE '(\|\| (true|echo .*)$|^echo )' || true)"
  echo "unguarded: $unguarded"
  [ -z "$unguarded" ]
}
