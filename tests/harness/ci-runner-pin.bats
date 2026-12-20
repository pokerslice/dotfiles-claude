#!/usr/bin/env bats
# Every GitHub Actions job must run on a VERSIONED runner image. AB#774:
# `ubuntu-latest` silently rolled forward to ubuntu-26.04, whose uutils
# coreutils `mkdir` exits 0 on a lost EEXIST race -- the mock board lock stopped
# being exclusive and every PR went red with nothing in the diff to blame. #169
# pinned ubuntu-24.04, but nothing guarded the pin; AB#778 (move to 26.04) must
# RE-pin to the next versioned image, not unpin back to a floating label.
#
# The same file proves ci.yml prints a toolchain fingerprint: AB#774 was first
# misdiagnosed as bash 5.3 by reading the runner provisioner's version instead
# of the image's, so the log must say outright which OS image, bash, coreutils
# flavour and jq a run got (before anything uses them), and which bats actually
# runs the suites (after the pinned bats is installed).
#
# Workflows are PARSED (ruby's YAML, as in verification-bar.bats and
# req-383.bats), never line-grepped: `"runs-on":`, `runs-on :`, flow mappings
# and explicit `? runs-on` keys are all valid YAML that a grep walks past.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
WORKFLOWS="${REPO_ROOT}/.github/workflows"
CI_YML="${WORKFLOWS}/ci.yml"

# The checker, run as `ruby -ryaml -e "$(_runner_pin_rb)" <dir>`. Every job in
# every *.yml/*.yaml under <dir> must carry `runs-on:` as a single string
# matching ubuntu-NN.NN, macos-NN or windows-NNNN. A job calling a LOCAL
# reusable workflow (`uses: ./.github/workflows/...`) is skipped -- that file's
# own jobs are scanned here. Offenders, printed as `file: jobs.<id>.runs-on:
# <value>` (or `.uses:`): *-latest, `${{ }}` expressions, lists, mappings,
# null, unknown labels, a job with neither runs-on nor uses, an EXTERNAL
# reusable workflow (its runner is not ours to guard), a file that does not
# parse, is not exactly one YAML document, or has no jobs mapping. Zero jobs
# scanned in total also fails: a scan that saw nothing must not pass.
_runner_pin_rb() {
  cat <<'RUBY'
re = /\A(ubuntu-\d{2}\.\d{2}|macos-\d{2}|windows-\d{4})\z/
dir = ARGV.fetch(0)
bad = false
scanned = 0
offend = lambda { |msg| puts msg; bad = true }
# FNM_DOTMATCH: a dot-named workflow (.x.yml) is still a workflow GitHub runs.
Dir.glob(["*.yml", "*.yaml"], File::FNM_DOTMATCH, base: dir).sort.each do |name|
  next if name == "." || name == ".."
  f = File.join(dir, name)
  next unless File.file?(f)
  begin
    text = File.read(f)
    ndocs = Psych.parse_stream(text).children.size
    raise "#{ndocs} YAML documents, expected exactly 1" unless ndocs == 1
    wf = YAML.safe_load(text, aliases: true)
  rescue StandardError => e
    offend.call("#{f}: YAML parse error (failing closed): #{e.message.lines.first.to_s.strip}")
    next
  end
  # Psych reads a bare `on:` key as boolean true; only `jobs` matters here.
  jobs = wf.is_a?(Hash) ? wf["jobs"] : nil
  unless jobs.is_a?(Hash)
    offend.call("#{f}: jobs: #{jobs.inspect} is not a mapping of jobs")
    next
  end
  jobs.each do |id, job|
    where = "#{f}: jobs.#{id}"
    unless job.is_a?(Hash)
      scanned += 1
      offend.call("#{where}: #{job.inspect} is not a job mapping")
      next
    end
    if job.key?("uses")
      u = job["uses"]
      next if u.is_a?(String) && u.start_with?("./.github/workflows/")
      scanned += 1
      offend.call("#{where}.uses: #{u.inspect} is an external reusable workflow (its runner is not guarded)")
      next
    end
    scanned += 1
    unless job.key?("runs-on")
      offend.call("#{where}.runs-on: <missing> (job has neither runs-on nor a local uses)")
      next
    end
    v = job["runs-on"]
    if !v.is_a?(String)
      offend.call("#{where}.runs-on: #{v.inspect} is not a single versioned runner image (#{v.class})")
    elsif !re.match?(v)
      offend.call("#{where}.runs-on: #{v} is not a versioned runner image")
    end
  end
end
if scanned.zero?
  puts "no jobs scanned under #{dir} (refusing a vacuous pass)"
  bad = true
end
exit(bad ? 1 : 0)
RUBY
}

# _check_runner_pins <dir> — run the checker; a missing ruby is a loud failure,
# never a skip.
_check_runner_pins() {
  if ! command -v ruby >/dev/null 2>&1; then
    echo "ruby is required to parse workflow YAML (refusing to skip the runner-pin gate)"
    return 1
  fi
  ruby -ryaml -e "$(_runner_pin_rb)" "$1"
}

# _step_run <file> <job> <exact step name> — print that step's run block;
# fails unless exactly one step in the job has that exact name.
_step_run() {
  ruby -ryaml -e '
    steps = YAML.safe_load(File.read(ARGV[0]), aliases: true)["jobs"][ARGV[1]]["steps"]
    hits = steps.select { |s| s.is_a?(Hash) && s["name"] == ARGV[2] }
    abort("#{hits.size} steps named #{ARGV[2].inspect} in jobs.#{ARGV[1]} of #{ARGV[0]}, expected 1") unless hits.size == 1
    print hits[0]["run"]' "$@"
}

# _step_index <file> <job> <exact step name> — 0-based position of that step in
# the job's full steps list (nameless steps count); exactly one must match.
_step_index() {
  ruby -ryaml -e '
    steps = YAML.safe_load(File.read(ARGV[0]), aliases: true)["jobs"][ARGV[1]]["steps"]
    idx = steps.each_index.select { |i| steps[i].is_a?(Hash) && steps[i]["name"] == ARGV[2] }
    abort("#{idx.size} steps named #{ARGV[2].inspect} in jobs.#{ARGV[1]}, expected 1") unless idx.size == 1
    print idx[0]' "$@"
}

# _first_suite_index <file> <job> — position of the first step whose run block
# invokes bats on something other than `--version` (i.e. runs a suite).
_first_suite_index() {
  ruby -ryaml -e '
    steps = YAML.safe_load(File.read(ARGV[0]), aliases: true)["jobs"][ARGV[1]]["steps"]
    i = steps.index { |s| s.is_a?(Hash) && s["run"].to_s.lines.any? { |l| l =~ /\A\s*bats\s+(?!--version)/ } }
    abort("no step runs a bats suite in jobs.#{ARGV[1]}") unless i
    print i' "$@"
}

# _exec_step <step name> <PATH dir> [VAR=value ...] — run ci.yml's bats-job
# step of that exact name (the job that runs the suites; AB#1097) the way a
# stricter-than-GitHub runner would (`bash -eo pipefail`), with a clean
# environment and PATH set to <PATH dir> only. Extra VAR=value pairs are passed
# into the environment. The lint job's copy of the fingerprint step is pinned
# identical to this one by the test below that compares the two.
_exec_step() {
  local name="$1" pathdir="$2"
  shift 2
  _step_run "$CI_YML" bats "$name" >"${BATS_TEST_TMPDIR}/step.sh"
  [ -s "${BATS_TEST_TMPDIR}/step.sh" ]
  run env -i PATH="$pathdir" "$@" "$BASH" -eo pipefail "${BATS_TEST_TMPDIR}/step.sh"
}

# _stub_toolchain <dir> — fake bash/mkdir/jq/bats/grep that print marker
# versions (bash prints a second line that `| head -1` must cut), plus the real
# `head` the probes pipe through. Nothing else is on that PATH.
_stub_toolchain() {
  local d="$1"
  mkdir -p "$d"
  printf '#!%s\nprintf "GNU bash, version MARKER-BASH\\nSECOND-LINE-MUST-BE-CUT\\n"\n' "$BASH" >"$d/bash"
  printf '#!%s\nprintf "mkdir (MARKER-COREUTILS) 9.4\\nSECOND-LINE-MUST-BE-CUT\\n"\n' "$BASH" >"$d/mkdir"
  printf '#!%s\necho "jq-MARKER-JQ"\n' "$BASH" >"$d/jq"
  printf '#!%s\necho "Bats MARKER-BATS"\n' "$BASH" >"$d/bats"
  # grep echoes its arguments so the test can pin WHAT the OS probe asks for.
  printf '#!%s\necho "MARKER-OS grep-args: $*"\n' "$BASH" >"$d/grep"
  chmod +x "$d/bash" "$d/mkdir" "$d/jq" "$d/bats" "$d/grep"
  ln -s "$(command -v head)" "$d/head"
}

setup() {
  FIX="${BATS_TEST_TMPDIR}/workflows"
  mkdir -p "$FIX"
}

# --- runner pin ---------------------------------------------------------------

@test "runner-pin: every real workflow pins a versioned runner image" {
  run _check_runner_pins "$WORKFLOWS"
  echo "$output"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "runner-pin: runs-on: ubuntu-latest fails, naming file and job" {
  printf 'name: x\non: push\njobs:\n  a:\n    runs-on: ubuntu-24.04\n  b:\n    runs-on: ubuntu-latest\n' >"$FIX/float.yml"
  run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"${FIX}/float.yml: jobs.b.runs-on: ubuntu-latest"* ]]
  # the pinned job is not reported
  [[ "$output" != *"jobs.a."* ]]
}

@test "runner-pin: a dot-named workflow file is scanned, not skipped" {
  printf 'jobs:\n  ok:\n    runs-on: ubuntu-24.04\n' >"$FIX/ok.yml"
  printf 'jobs:\n  h:\n    runs-on: ubuntu-latest\n' >"$FIX/.hidden.yml"
  run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"${FIX}/.hidden.yml: jobs.h.runs-on: ubuntu-latest"* ]]
  [[ "$output" != *"ok.yml"* ]]
}

@test "runner-pin: quoted and commented pinned values pass" {
  printf 'jobs:\n  a:\n    runs-on: "ubuntu-24.04"\n  b:\n    runs-on: '"'"'macos-15'"'"'   # arm\n  c:\n    runs-on: windows-2022\n' >"$FIX/ok.yaml"
  run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -eq 0 ]
  [ -z "$output" ]
}

@test "runner-pin: quoted floating labels, expressions, lists, mappings, null and unknown labels all fail" {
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
  g:
    runs-on:
      group: big-runners
  h:
    runs-on:
  ok:
    runs-on: ubuntu-24.04
EOF
  run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"bad.yml: jobs.a.runs-on: macos-latest"* ]]
  [[ "$output" == *"bad.yml: jobs.b.runs-on: \${{ matrix.os }}"* ]]
  [[ "$output" == *"bad.yml: jobs.c.runs-on: [\"self-hosted\", \"linux\"]"* ]]
  [[ "$output" == *"bad.yml: jobs.d.runs-on: [\"ubuntu-24.04\"]"* ]]
  [[ "$output" == *"bad.yml: jobs.e.runs-on: self-hosted"* ]]
  [[ "$output" == *"bad.yml: jobs.f.runs-on: ubuntu-24.04-arm"* ]]
  [[ "$output" == *"bad.yml: jobs.g.runs-on: {"*"group"*"(Hash)"* ]]
  [[ "$output" == *"bad.yml: jobs.h.runs-on: nil"* ]]
  [[ "$output" != *"jobs.ok."* ]]
}

@test "runner-pin: every YAML spelling of the runs-on key is seen (quoted, spaced, flow, explicit)" {
  cat >"$FIX/spell.yml" <<'EOF'
jobs:
  dq:
    "runs-on": ubuntu-latest
  sq:
    'runs-on': macos-latest
  sp:
    runs-on : ubuntu-latest
  fm: {runs-on: ubuntu-latest, steps: [{run: echo}]}
  fmq: {"runs-on": windows-latest}
  ek:
    ? runs-on
    : ubuntu-latest
  ok: {"runs-on": "ubuntu-24.04"}
EOF
  run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"spell.yml: jobs.dq.runs-on: ubuntu-latest"* ]]
  [[ "$output" == *"spell.yml: jobs.sq.runs-on: macos-latest"* ]]
  [[ "$output" == *"spell.yml: jobs.sp.runs-on: ubuntu-latest"* ]]
  [[ "$output" == *"spell.yml: jobs.fm.runs-on: ubuntu-latest"* ]]
  [[ "$output" == *"spell.yml: jobs.fmq.runs-on: windows-latest"* ]]
  [[ "$output" == *"spell.yml: jobs.ek.runs-on: ubuntu-latest"* ]]
  [[ "$output" != *"jobs.ok."* ]]
}

@test "runner-pin: external reusable workflows and jobs with no runs-on fail; local reusable workflows are skipped" {
  cat >"$FIX/uses.yml" <<'EOF'
jobs:
  local:
    uses: ./.github/workflows/ci.yml
  ext:
    uses: octo/repo/.github/workflows/x.yml@v1
  none:
    steps:
      - run: echo hi
  notjob: just-a-string
  ok:
    runs-on: ubuntu-24.04
EOF
  run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"uses.yml: jobs.ext.uses: \"octo/repo/.github/workflows/x.yml@v1\" is an external reusable workflow"* ]]
  [[ "$output" == *"uses.yml: jobs.none.runs-on: <missing>"* ]]
  [[ "$output" == *"uses.yml: jobs.notjob: \"just-a-string\" is not a job mapping"* ]]
  [[ "$output" != *"jobs.local"* ]]
  [[ "$output" != *"jobs.ok."* ]]
}

@test "runner-pin: unparseable YAML, multi-document files and a missing jobs mapping fail closed" {
  printf 'jobs:\n  a:\n    runs-on: [ubuntu-24.04\n' >"$FIX/broken.yml"
  printf 'jobs:\n  a:\n    runs-on: ubuntu-24.04\n---\njobs:\n  b:\n    runs-on: ubuntu-latest\n' >"$FIX/multi.yml"
  printf 'name: x\non: push\n' >"$FIX/nojobs.yaml"
  printf 'jobs:\n  ok:\n    runs-on: ubuntu-24.04\n' >"$FIX/ok.yml"
  run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"broken.yml: YAML parse error (failing closed)"* ]]
  [[ "$output" == *"multi.yml: YAML parse error (failing closed): 2 YAML documents"* ]]
  [[ "$output" == *"nojobs.yaml: jobs: nil is not a mapping of jobs"* ]]
  [[ "$output" != *"ok.yml"* ]]
}

@test "runner-pin: zero jobs scanned fails (no vacuous pass)" {
  # a comment-only mention, and a workflow made only of local reusable calls
  printf 'name: x\non: push\njobs: {}\n# runs-on: ubuntu-24.04 (comment only)\n' >"$FIX/empty.yml"
  printf 'jobs:\n  q:\n    uses: ./.github/workflows/ci.yml\n' >"$FIX/caller.yml"
  run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no jobs scanned under ${FIX}"* ]]
  run _check_runner_pins "${BATS_TEST_TMPDIR}/does-not-exist"
  [ "$status" -ne 0 ]
  [[ "$output" == *"no jobs scanned"* ]]
}

@test "runner-pin: a missing ruby fails loudly instead of skipping" {
  mkdir -p "${BATS_TEST_TMPDIR}/noruby"
  printf 'jobs:\n  ok:\n    runs-on: ubuntu-24.04\n' >"$FIX/ok.yml"
  PATH="${BATS_TEST_TMPDIR}/noruby" run _check_runner_pins "$FIX"
  echo "$output"
  [ "$status" -ne 0 ]
  [[ "$output" == *"ruby is required"* ]]
}

# --- toolchain fingerprint ----------------------------------------------------

@test "toolchain fingerprint: OS/tool step precedes the installs; pinned-bats step sits between the bats install and the first suite" {
  # the bats job (AB#1097: the job that runs the suites) carries the whole order
  early="$(_step_index "$CI_YML" bats "Toolchain fingerprint")"
  shellcheck_install="$(_step_index "$CI_YML" bats "Install pinned ShellCheck")"
  bats_install="$(_step_index "$CI_YML" bats "Install pinned bats")"
  pinned="$(_step_index "$CI_YML" bats "Toolchain fingerprint (pinned bats)")"
  suite="$(_first_suite_index "$CI_YML" bats)"
  echo "early=$early shellcheck_install=$shellcheck_install bats_install=$bats_install pinned=$pinned suite=$suite"
  [ "$early" -lt "$shellcheck_install" ]
  [ "$bats_install" -lt "$pinned" ]
  [ "$pinned" -lt "$suite" ]
  # the lint job, too, prints the fingerprint before it installs anything
  early="$(_step_index "$CI_YML" lint "Toolchain fingerprint")"
  shellcheck_install="$(_step_index "$CI_YML" lint "Install pinned ShellCheck")"
  echo "lint: early=$early shellcheck_install=$shellcheck_install"
  [ "$early" -lt "$shellcheck_install" ]
}

@test "toolchain fingerprint: the lint and bats jobs run the identical fingerprint and ShellCheck install blocks" {
  local name a b
  for name in "Toolchain fingerprint" "Install pinned ShellCheck"; do
    a="$(_step_run "$CI_YML" lint "$name")"
    b="$(_step_run "$CI_YML" bats "$name")"
    echo "== $name"
    [ -n "$a" ]
    [ "$a" = "$b" ] || { echo "lint and bats differ in '$name'"; diff <(printf '%s\n' "$a") <(printf '%s\n' "$b"); return 1; }
  done
}

@test "toolchain fingerprint: with no tool on PATH every probe fails and the step still exits 0" {
  mkdir -p "${BATS_TEST_TMPDIR}/empty"
  _exec_step "Toolchain fingerprint" "${BATS_TEST_TMPDIR}/empty"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"runner image: unknown unknown"* ]]

  _exec_step "Toolchain fingerprint (pinned bats)" "${BATS_TEST_TMPDIR}/empty"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"bats: not on PATH"* ]]
  [[ "$output" == *"bats: --version failed"* ]]
}

@test "toolchain fingerprint: prints OS image, bash, coreutils flavour and jq; the pinned-bats step prints which bats and its version" {
  stub="${BATS_TEST_TMPDIR}/stub"
  _stub_toolchain "$stub"
  _exec_step "Toolchain fingerprint" "$stub" ImageOS=MARKER-IMAGEOS ImageVersion=MARKER-IMAGEVER
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  # the OS probe must ask /etc/os-release for PRETTY_NAME and VERSION_ID
  probe="$(printf '%s\n' "$output" | sed -n 's/^MARKER-OS grep-args: //p')"
  echo "probe=$probe"
  [[ "$probe" == *"PRETTY_NAME"* ]]
  [[ "$probe" == *"VERSION_ID"* ]]
  [[ "$probe" == *"/etc/os-release"* ]]
  [[ "$output" == *"runner image: MARKER-IMAGEOS MARKER-IMAGEVER"* ]]
  [[ "$output" == *"GNU bash, version MARKER-BASH"* ]]
  [[ "$output" == *"mkdir (MARKER-COREUTILS)"* ]]
  [[ "$output" == *"jq-MARKER-JQ"* ]]
  [[ "$output" != *"SECOND-LINE-MUST-BE-CUT"* ]]
  # bats is NOT probed here: the pinned bats is not installed yet, and a
  # runner-bundled one would be an unpinned version.
  [[ "$output" != *"MARKER-BATS"* ]]

  _exec_step "Toolchain fingerprint (pinned bats)" "$stub"
  echo "status=$status output=$output"
  [ "$status" -eq 0 ]
  [[ "$output" == *"${stub}/bats"* ]]
  [[ "$output" == *"Bats MARKER-BATS"* ]]
}
