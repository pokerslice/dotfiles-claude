#!/usr/bin/env bats
# tests/lib/fixture-repo.bash and the rule it carries (AB#1156): a fixture
# repository that is cloned starts no background maintenance, and every bare
# clone under tests/ is made by fixture_bare_clone, or is listed below.
#
# What the guard reads: each file under tests/, a line with its backslash
# continuations joined, comment lines skipped. It flags a line holding the word
# `clone` and a --bare or --mirror option, in either order. It does NOT see an
# option or a subcommand held in a variable, a git alias, or a command spread
# over lines without a backslash.
# DEFERRED: AB#1179 — R-2, R-3, R-5

load '../lib/fixture-repo'

setup() {
  REPO_ROOT="$(cd "$BATS_TEST_DIRNAME/../.." && pwd -P)"
  T="$(cd -P "$BATS_TEST_TMPDIR" && pwd)"
  # A developer's own maintenance.auto=false would pass every assertion here.
  export GIT_CONFIG_GLOBAL="$T/absent.gitconfig" GIT_CONFIG_NOSYSTEM=1
}

# --- helpers -----------------------------------------------------------------

# src_repo DIR — a repository with one commit and NO settings in its own config.
src_repo() {
  git init -q -b main "$1"
  git -C "$1" config user.name fixture
  git -C "$1" config user.email fixture@example.invalid
  git -C "$1" -c maintenance.auto=false commit -q --allow-empty -m one
}

# settings REPO — the three values in REPO's own config, "unset" for a missing one.
settings() {
  local key gitdir="$1"
  [ ! -d "$gitdir/.git" ] || gitdir="$gitdir/.git"
  for key in maintenance.auto gc.auto receive.autogc; do
    printf '%s=%s ' "$key" "$(git config --file "$gitdir/config" --get "$key" || echo unset)"
  done
}

# is_quiet REPO — REPO's own config holds all three, else says what it holds.
is_quiet() {
  local got
  got="$(settings "$1")"
  [ "$got" = 'maintenance.auto=false gc.auto=0 receive.autogc=false ' ] \
    || { echo "$1: $got" >&2; return 1; }
}

# traced FILE COMMAND... — run COMMAND, git's trace of it and its children in FILE.
traced() {
  local file="$1"; shift
  GIT_TRACE="$file" "$@"
}

# started_maintenance FILE — the trace shows git starting maintenance, or the
# `gc --auto` an older git starts instead.
started_maintenance() {
  grep -qE 'run_command: git (maintenance run|gc) ' "$1"
}

# --- the settings ------------------------------------------------------------

@test "AB#1156: the template, and a copy of it, start no maintenance after a commit" {
  src_repo "$T/src"
  # control: the same trace shows the start where the settings are absent (in the
  # foreground, so nothing outlives the test)
  traced "$T/control.trace" git -C "$T/src" -c maintenance.autoDetach=false -c gc.autoDetach=false \
    commit -q --allow-empty -m control
  started_maintenance "$T/control.trace"

  fixture_repo_build_template "$T/src" "$T/template"
  fixture_repo_copy "$T/template" "$T/copy"
  is_quiet "$T/template"
  is_quiet "$T/copy"
  git -C "$T/copy" config user.name fixture
  git -C "$T/copy" config user.email fixture@example.invalid
  traced "$T/copy.trace" git -C "$T/copy" commit -q --allow-empty -m two
  grep -q 'built-in: git commit' "$T/copy.trace"
  ! started_maintenance "$T/copy.trace"
}

@test "AB#1156: a push into the bare origin fixture_bare_clone makes starts no maintenance there" {
  src_repo "$T/src"
  fixture_bare_clone "$T/src" "$T/origin.git"
  is_quiet "$T/origin.git"
  [ "$(git -C "$T/origin.git" rev-parse --is-bare-repository)" = true ]

  # control: an origin without the settings does start it on a push
  local bare=--bare
  git clone -q "$bare" "$T/src" "$T/control.git"
  git -C "$T/control.git" config maintenance.autoDetach false
  git -C "$T/control.git" config gc.autoDetach false
  git -C "$T/src" -c maintenance.auto=false commit -q --allow-empty -m two
  traced "$T/control.trace" git -C "$T/src" -c maintenance.auto=false push -q "$T/control.git" main
  started_maintenance "$T/control.trace"

  # the pusher's own maintenance is off, so a start in this trace is the origin's
  traced "$T/origin.trace" git -C "$T/src" -c maintenance.auto=false push -q "$T/origin.git" main
  grep -q 'built-in: git receive-pack' "$T/origin.trace"
  ! started_maintenance "$T/origin.trace"
}

@test "AB#1156: fixture_bare_clone runs the clone through the git command it is given" {
  src_repo "$T/src"
  recording_git() { printf '%s\n' "$*" >>"$T/calls"; git "$@"; }
  local wrapper=(recording_git -c core.hooksPath=/dev/null)
  fixture_bare_clone "$T/src" "$T/origin.git" "${wrapper[@]}"
  local bare=--bare
  [ "$(cat "$T/calls")" = "-c core.hooksPath=/dev/null clone -q $bare $T/src $T/origin.git" ]
  is_quiet "$T/origin.git"
}

@test "AB#1156: a failed clone or a failed config write fails the helper" {
  src_repo "$T/src"
  run fixture_bare_clone "$T/absent" "$T/origin.git"
  [ "$status" -ne 0 ]
  run fixture_repo_build_template "$T/absent" "$T/template"
  [ "$status" -ne 0 ]

  # the clone succeeds, and the config of what it made cannot be written
  locked_git() { git "$@" && : >"$T/locked.git/config.lock"; }
  run fixture_bare_clone "$T/src" "$T/locked.git" locked_git
  [ "$status" -ne 0 ]
  [[ "$output" == *"could not lock config file"* ]]

  # no repository: refused, and nothing is written there
  mkdir "$T/plain"
  run fixture_repo_quiet "$T/plain"
  [ "$status" -ne 0 ]
  [[ "$output" == *"is not a git repository"* ]]
  [ ! -e "$T/plain/config" ]
  run fixture_repo_quiet ''
  [ "$status" -ne 0 ]
}

@test "AB#1156: the gate-hooks fixtures that are cloned have maintenance off" {
  (
    load gate-hooks-helpers
    _roll_out() { :; }   # the rollout of a release is not what is under test
    WORK="$T/work"
    mkdir "$WORK"
    _harness_fixture
    is_quiet "$WORK/seed"
    is_quiet "$UP"
    mkrepo_default "$WORK/project" trunk
    is_quiet "$WORK/project.origin.git"
  )
}

# --- the guard ---------------------------------------------------------------

# bare_clone_lines ROOT — "path: line" for each bare clone under ROOT/tests.
bare_clone_lines() {
  (
    cd "$1" || exit 1
    find tests -type f -print0 | LC_ALL=C xargs -0 awk '
      FNR == 1 { joined = "" }
      joined == "" && /^[[:space:]]*#/ { next }
      /\\$/ { joined = joined substr($0, 1, length($0) - 1); next }
      {
        line = joined $0; joined = ""
        if (line !~ /(^|[[:space:]("\047])clone([[:space:])"\047]|$)/) next
        if (line !~ /(^|[[:space:](="\047])--(ba(re?)?|mi(r(r(or?)?)?)?)([[:space:])=;&|<>"\047]|$)/) next
        gsub(/[[:space:]]+/, " ", line); sub(/^ /, "", line); sub(/ $/, "", line)
        print FILENAME ": " line
      }'
  )
}

# The bare clones that are not fixture_bare_clone's callers, each with why.
# @bare@ stands for the option, so that this list is not a finding itself.
allowed_bare_clones() {
  sed 's/@bare@/--bare/' <<'EOF'
tests/lib/fixture-repo.bash: "$@" clone -q @bare@ "$src" "$dest" || return 1
tests/requirements/req-1029.bats: git clone -q @bare@ "$ORIGIN" "$STORE_AT/.install-work.byhand/origin.git"
EOF
  # 1: the helper itself.
  # 2: a script the test writes and runs under its own bash, where no helper is
  #    loaded. It stands in for install.sh's own work clone, and clones ORIGIN,
  #    which the helper made.
}

# bare_clone_check ROOT — fails, naming each, on a bare clone under ROOT/tests
# that is not listed, and on a listed one that is not there.
bare_clone_check() {
  local new stale
  bare_clone_lines "$1" >"$T/found.raw" || return 1
  LC_ALL=C sort "$T/found.raw" >"$T/found"
  allowed_bare_clones | LC_ALL=C sort >"$T/allowed"
  new="$(LC_ALL=C comm -23 "$T/found" "$T/allowed")"
  stale="$(LC_ALL=C comm -13 "$T/found" "$T/allowed")"
  [ -z "$new" ] || printf 'a bare clone not made by fixture_bare_clone (tests/lib/fixture-repo.bash):\n%s\n' "$new"
  [ -z "$stale" ] || printf 'listed as allowed, but not there:\n%s\n' "$stale"
  [ -z "$new$stale" ]
}

# listed_tree ROOT — a tree holding only the files the list names, as they are.
listed_tree() {
  mkdir -p "$1/tests/lib" "$1/tests/requirements"
  cp "$REPO_ROOT/tests/lib/fixture-repo.bash" "$1/tests/lib/"
  cp "$REPO_ROOT/tests/requirements/req-1029.bats" "$1/tests/requirements/"
}

# spelled — stdin with the placeholders turned into the options.
spelled() { sed -e 's/@bare@/--bare/g' -e 's/@mirror@/--mirror/g' -e 's/@short@/--mirr/g'; }

@test "AB#1156: no file under tests/ makes a bare clone but the helper and the listed ones" {
  run bare_clone_check "$REPO_ROOT"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "AB#1156: the guard fails on a bare clone added under tests/, in each spelling it covers" {
  listed_tree "$T/tree"
  run bare_clone_check "$T/tree"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }   # control

  local added="$T/tree/tests/deep/er/added.sh" spelling n=0
  mkdir -p "${added%/*}"
  while IFS= read -r spelling; do
    # '\n' in a row is a line break in the file
    printf '%b\n' "$(spelled <<<"$spelling")" >"$added"
    run bare_clone_check "$T/tree"
    [ "$status" -eq 1 ] && [[ "$output" == *"tests/deep/er/added.sh: "* ]] \
      || { echo "not caught: $spelling ($status) $output" >&2; return 1; }
    n=$((n + 1))
  done <<'EOF'
git clone @bare@ "$a" "$b"
git clone -q --no-hardlinks @bare@ "$a" "$b"
git clone "$a" "$b" @bare@
git clone @mirror@ "$a" "$b"
git clone @short@ "$a" "$b"
git @bare@ clone "$a" "$b"
git -C "$a" clone -q @bare@ . "$b"
  fx_git clone -q @bare@ "$a" "$b"
  "${fxg[@]}" clone -q @bare@ "$a" "$b"
g clone @bare@;
for u in x y; do git clone -q @bare@ "$ORIGIN" "$u"; done
bash -c 'git clone @bare@ a b'
args=(clone @bare@); git "${args[@]}"
git clone -q \\\n  @bare@ "$a" "$b"
git \\\n  clone \\\n  -q \\\n  @mirror@ "$a" "$b"
EOF
  [ "$n" -eq 15 ]
}

@test "AB#1156: the guard passes what is no bare clone" {
  listed_tree "$T/tree"
  spelled >"$T/tree/tests/other.sh" <<'EOF'
git init -q @bare@ "$r.origin.git"
git push @mirror@ origin
git clone -q "$a" "$b"
git init -q @bare@ "$PARENT/clone.git"
  # git clone -q @bare@ "$a" "$b"
EOF
  run bare_clone_check "$T/tree"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

@test "AB#1156: the guard fails when a listed line or file is gone" {
  listed_tree "$T/tree"
  local listed="$T/tree/tests/requirements/req-1029.bats"
  run bare_clone_check "$T/tree"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }   # control
  # a second copy of a listed line is one more than is listed
  grep -F '.install-work.byhand/origin.git' "$listed" | grep -F 'clone' >>"$listed"
  run bare_clone_check "$T/tree"
  [ "$status" -eq 1 ] && [[ "$output" == *"not made by fixture_bare_clone"* ]] \
    || { echo "$output" >&2; return 1; }

  grep -vF '.install-work.byhand/origin.git' "$REPO_ROOT/tests/requirements/req-1029.bats" >"$listed"
  run bare_clone_check "$T/tree"
  [ "$status" -eq 1 ] && [[ "$output" == *"listed as allowed, but not there:"*req-1029.bats* ]] \
    || { echo "$output" >&2; return 1; }

  rm "$listed"
  run bare_clone_check "$T/tree"
  [ "$status" -eq 1 ] && [[ "$output" == *"listed as allowed, but not there:"*req-1029.bats* ]] \
    || { echo "$output" >&2; return 1; }
}
