#!/usr/bin/env bats
# @verifies REQ-383
# AB664 -- at the top governance rung, only external skills the tracked
# allowlist names may sit in ~/.claude/skills; every other one is denied.
#
# REQ-383 (Zero Trust R7, supply-chain integrity) asks that a third-party tool
# is assessed before it is trusted. A skill is executable content: Claude Code
# loads every skill directory in ~/.claude/skills into every session. So
# scripts/install.sh now admits exactly two kinds of entry there -- the links it
# makes to the first-party skills in home/skills, and the external skills
# scripts/skills-allowlist.json (schema skills-allowlist/v1, protected in
# .claude/gate.json) names. Everything else is an unlisted external skill: at
# the top rung install.sh and install.sh --check FAIL on it, and apply does not
# project an unlisted symlink offered under home/skills; below the top rung it
# is a warning. The artifact is read from the repo only, ships empty, and a
# missing or malformed one is read as an empty list (every external skill
# denied). An allowlisted name is admitted only as a real directory; Claude
# Code's own .trash and .staging folders (exact names) are exempt only as real
# directories without a SKILL.md of their own, with a note line. A home/skills
# entry that is a symlink (dangling included) or holds one, a symlinked or
# symlink-reached home/skills, and a symlinked or unlistable ~/.claude/skills
# are findings.
#
# Also here, carried from AB#663's security review and AB#831's code review:
#   * SR-12 -- syncClaudeAiSkills ships as literal false in the three shared
#     settings files, and the AB#663 shared-settings section fails otherwise;
#   * CR2/CR3 -- a regression test that re-adding the plugin and marketplace
#     AB#831 removed fails that section.
#
# Tests named `REQ-383: ...` demonstrate the allowlist behaviour the work item
# accepts on. The others (named `AB664 ...`) are fail-closed hardening, wiring
# and seam controls, not REQ-383 evidence.
#
# HERMETIC. The install tests source scripts/install.sh (its documented test
# affordance) out of a plain fixture directory -- the working-tree install.sh,
# governance resolver, allowlist and gate.json, plus two stand-in first-party
# skills -- with HOME pointed into BATS_TEST_TMPDIR, and call the very
# functions apply and --check call for skills: project_skills and
# check_skills_projection. The operator's ~/.claude is never touched. One test
# runs the whole installer end to end in a throwaway clone; it skips, saying
# so, only where the environment refuses writes to a .claude/hooks path (a
# Claude Code sandbox does), because a full install must create one. The
# validate-config sections run CUT OUT of validate-config.sh against fixture
# copies, the AB#663 seam; one test runs the whole linter.

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
load '../lib/fixture-repo'

ALLOW_REL='scripts/skills-allowlist.json'
P663_GATE='Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)'
P663_HEADER="echo \"== ${P663_GATE} ==\""
P663_END='[ "$p663_fail" -eq 0 ] || fail=1'
SAL_GATE='External-skills allowlist artifact is well-formed (scripts/skills-allowlist.json, AB#664)'
SAL_HEADER="echo \"== ${SAL_GATE} ==\""
SAL_END='[ "$sal_fail" -eq 0 ] || fail=1'
SETTINGS_FILES=(home/settings.base.json settings.json settings.example.json)
SKILLS_SYNC_WHY='the shared settings set it to false, so no claude.ai-synced skill loads'
CLEAN_LINE_TAIL='holds only projected first-party skills and skills scripts/skills-allowlist.json names'

# cut_section HEADER END OUT -- the lines of validate-config.sh from HEADER to
# END, wrapped so the seam prints its verdict last. When the section is not
# there, OUT is removed and run_in_fx fails the test that needs it -- only
# that test, so the others still judge what they test.
cut_section() {
  {
    printf '%s\n' 'set -uo pipefail' 'fail=0'
    CS_H="$1" CS_E="$2" \
      awk '$0 == ENVIRON["CS_H"] { on = 1 } on { print } on && $0 == ENVIRON["CS_E"] { on = 0 }' \
      "${REPO_ROOT}/scripts/validate-config.sh"
    # shellcheck disable=SC2016  # expanded by the seam, not here
    printf '%s\n' 'echo "verdict: fail=$fail"'
  } >"$3"
  grep -qxF "$1" "$3" && grep -qxF "$2" "$3" || rm -f "$3"
}

setup_file() {
  cut_section "$P663_HEADER" "$P663_END" "${BATS_FILE_TMPDIR}/p663-seam.sh"
  cut_section "$SAL_HEADER" "$SAL_END" "${BATS_FILE_TMPDIR}/sal-seam.sh"
  # drive.sh INSTALL MODE FUNCTION... -- source INSTALL the way `install.sh`
  # (MODE apply) or `install.sh --check` (MODE check) runs, call each FUNCTION,
  # then print the run's verdict: fail=1 is what makes install.sh exit 1. RUN_WORK
  # stands in for the work directory main makes in the release store before any
  # of them runs (AB#1056): the allowlist snapshot is made there and nowhere else.
  cat >"${BATS_FILE_TMPDIR}/drive.sh" <<'EOF'
inst="$1" mode="$2"
shift 2
fns=("$@")
if [ "$mode" = check ]; then set -- --check; else set --; fi
# shellcheck source=/dev/null
. "$inst"
RUN_WORK="${DRIVE_WORK-$BATS_TEST_TMPDIR/run-work}"
[ -z "$RUN_WORK" ] || mkdir -p "$RUN_WORK"
for fn in "${fns[@]}"; do "$fn"; done
echo "verdict: fail=$fail"
EOF
}

setup() {
  local t
  t="$(cd -P "$BATS_TEST_TMPDIR" && pwd)"
  FAKE_HOME="$t/home"
  FX_REPO="$t/repo"
  OUTSIDE="$t/outside"
  mkdir -p "$FAKE_HOME" "$OUTSIDE" "$FX_REPO/scripts" "$FX_REPO/.claude" "$FX_REPO/home/skills" "$FX_REPO/home/hooks"
  export HOME="$FAKE_HOME"
  fixture_installer_env
  SKILLS="$FAKE_HOME/.claude/skills"
  cp "$REPO_ROOT/scripts/install.sh" "$REPO_ROOT/scripts/governance-profile.sh" "$FX_REPO/scripts/"
  cp "$REPO_ROOT/home/hooks/lib.sh" "$FX_REPO/home/hooks/"   # install.sh sources it (AB#1041)
  cp "$REPO_ROOT/$ALLOW_REL" "$FX_REPO/$ALLOW_REL"
  cp "$REPO_ROOT/.claude/gate.json" "$FX_REPO/.claude/gate.json"
  skill_dir "$FX_REPO/home/skills/alpha"
  skill_dir "$FX_REPO/home/skills/beta"
}

# Tests that take a mode away from a fixture directory give it back, so bats
# can remove the test's temp tree.
teardown() {
  chmod -R u+rwx "$BATS_TEST_TMPDIR" 2>/dev/null || true
}

# --- install.sh helpers -------------------------------------------------------

apply_skills() { run bash "$BATS_FILE_TMPDIR/drive.sh" "$FX_REPO/scripts/install.sh" apply project_skills; }
check_skills() { run bash "$BATS_FILE_TMPDIR/drive.sh" "$FX_REPO/scripts/install.sh" check check_skills_projection; }

# verdict N -- the driven run ended with fail=N.
verdict() { [ "$(tail -n 1 <<<"$output")" = "verdict: fail=$1" ]; }

# clean -- project the stand-in skills; nothing to report.
clean() {
  apply_skills
  verdict 0 && ! grep -q '^FAIL' <<<"$output" \
    || { printf 'clean projection failed:\n%s\n' "$output" >&2; return 1; }
}

# set_allow JSON-ARRAY -- the fixture's allowlist, well-formed.
set_allow() {
  printf '{"schema":"skills-allowlist/v1","allow":%s}\n' "$1" >"$FX_REPO/$ALLOW_REL"
}

# set_rung PROFILE [DIALS-JSON] -- the fixture's declared governance rung.
set_rung() {
  local gate="$FX_REPO/.claude/gate.json" tmp="$BATS_TEST_TMPDIR/gate.json"
  jq --arg p "$1" --argjson d "${2:-null}" \
    '.governance = $p | if $d == null then del(.dials) else .dials = $d end' "$gate" >"$tmp"
  mv "$tmp" "$gate"
}

# skill_dir PATH -- a minimal skill directory.
skill_dir() { mkdir -p "$1" && printf -- '---\nname: x\ndescription: x\n---\nx\n' >"$1/SKILL.md"; }

unlisted_line() {
  printf '%s/%s is an external skill that %s does not name' "$SKILLS" "$1" "$ALLOW_REL"
}

# has_fail TEXT / has_warn TEXT -- a FAIL / warn line carrying TEXT.
has_fail() { grep -F "FAIL: " <<<"$output" | grep -qF -- "$1"; }
has_warn() { grep -F "warn: " <<<"$output" | grep -qF -- "$1"; }

# --- install.sh: the allowlist (REQ-383 evidence) ----------------------------

@test "REQ-383: AB664 at the top rung install refuses an unlisted external skill: it fails, names it, and neither links nor deletes it" {
  skill_dir "$SKILLS/hand-dropped"
  skill_dir "$OUTSIDE/offered"
  ln -s "$OUTSIDE/offered" "$FX_REPO/home/skills/offered"

  apply_skills
  verdict 1 && has_fail "$(unlisted_line hand-dropped)" && has_fail "[top rung 'regulated']" \
    && has_fail "$FX_REPO/home/skills/offered is a symlink" \
    && has_fail "an external skill offered for projection that $ALLOW_REL does not name" \
    || { echo "$output" >&2; return 1; }
  # Not projected; the hand-dropped skill is reported, never removed; every
  # first-party skill is projected.
  [ ! -L "$SKILLS/offered" ]
  [ ! -e "$SKILLS/offered" ]
  [ -f "$SKILLS/hand-dropped/SKILL.md" ]
  [ "$(readlink "$SKILLS/alpha")" = "$FX_REPO/home/skills/alpha" ]
  [ "$(readlink "$SKILLS/beta")" = "$FX_REPO/home/skills/beta" ]
}

@test "REQ-383: AB664 --check fails on every hand-dropped unlisted skill: a directory, a dot-named one, a link out, a first-party skill linked under another name" {
  clean
  check_skills
  verdict 0 && grep -qxF "ok:   $SKILLS $CLEAN_LINE_TAIL" <<<"$output" || { echo "$output" >&2; return 1; }

  local kind name
  for kind in dir dotdir linkout alias dangling; do
    case "$kind" in
      dir)      name=planted;     skill_dir "$SKILLS/$name" ;;
      dotdir)   name=.planted;    skill_dir "$SKILLS/$name" ;;
      linkout)  name=linked;      skill_dir "$OUTSIDE/linked"; ln -s "$OUTSIDE/linked" "$SKILLS/$name" ;;
      alias)    name=alpha-alias; ln -s "$FX_REPO/home/skills/alpha" "$SKILLS/$name" ;;
      dangling) name=later;       ln -s "$OUTSIDE/not-yet" "$SKILLS/$name" ;;
    esac
    check_skills
    verdict 1 && has_fail "$(unlisted_line "$name")" && ! grep -qF "$CLEAN_LINE_TAIL" <<<"$output" \
      || { printf '%s: want --check to fail naming it, got:\n%s\n' "$kind" "$output" >&2; return 1; }
    rm -rf "${SKILLS:?}/$name"
  done

  # A plain file is not a loadable skill and does not fail; a name carrying a
  # newline is printed escaped, on one line.
  : >"$SKILLS/.DS_Store"
  check_skills
  verdict 0 || { echo "$output" >&2; return 1; }
  skill_dir "$SKILLS/$(printf 'x\nFAIL: forged')"
  check_skills
  verdict 1 && has_fail "$SKILLS/\$'x\\nFAIL: forged' is an external skill" \
    && ! grep -q '^FAIL: forged' <<<"$output" \
    || { echo "$output" >&2; return 1; }
}

@test "REQ-383: AB664 an allowlist written to an unmanaged file does not admit a skill" {
  clean
  skill_dir "$SKILLS/sneaky"
  local doc='{"schema":"skills-allowlist/v1","allow":["sneaky"]}'
  # Every place in the runtime someone with write access to it might try.
  printf '%s' "$doc" >"$FAKE_HOME/.claude/skills-allowlist.json"
  mkdir -p "$FAKE_HOME/.claude/scripts"
  printf '%s' "$doc" >"$FAKE_HOME/.claude/scripts/skills-allowlist.json"
  printf '%s' "$doc" >"$SKILLS/sneaky/skills-allowlist.json"
  printf '{"model":"opus","skillsAllowlist":["sneaky"],"allow":["sneaky"]}' >"$FAKE_HOME/.claude/settings.machine.json"

  check_skills
  verdict 1 && has_fail "$(unlisted_line sneaky)" || { echo "$output" >&2; return 1; }
  apply_skills
  verdict 1 && has_fail "$(unlisted_line sneaky)" || { echo "$output" >&2; return 1; }
}

@test "REQ-383: AB664 an allowlisted external skill is accepted by install and --check, stays in place, and an allowlisted offered link is projected" {
  set_allow '["team-skill","vendored"]'
  skill_dir "$SKILLS/team-skill"
  skill_dir "$OUTSIDE/vendored"
  ln -s "$OUTSIDE/vendored" "$FX_REPO/home/skills/vendored"

  apply_skills
  verdict 0 && ! grep -q '^FAIL' <<<"$output" || { echo "$output" >&2; return 1; }
  [ "$(readlink "$SKILLS/vendored")" = "$FX_REPO/home/skills/vendored" ]
  [ -f "$SKILLS/vendored/SKILL.md" ]
  [ -f "$SKILLS/team-skill/SKILL.md" ]
  # The projected offered link is not silent: a note names where it resolves.
  local note="note: $FX_REPO/home/skills/vendored is a symlink (→ $OUTSIDE/vendored), resolving to $OUTSIDE/vendored — allowlisted, so it is projected"
  grep -qF "$note" <<<"$output" || { echo "$output" >&2; return 1; }
  check_skills
  verdict 0 && grep -qxF "ok:   $SKILLS $CLEAN_LINE_TAIL" <<<"$output" && grep -qF "$note" <<<"$output" \
    || { echo "$output" >&2; return 1; }
  # One name more on disk than on the list still fails.
  skill_dir "$SKILLS/team-skill-2"
  check_skills
  verdict 1 && has_fail "$(unlisted_line team-skill-2)" || { echo "$output" >&2; return 1; }
}

@test "REQ-383: AB664 a missing, malformed or ambiguous allowlist fails closed: install and --check fail and an otherwise allowlisted skill is unlisted" {
  clean
  skill_dir "$SKILLS/team-skill"
  local row body why f="$FX_REPO/$ALLOW_REL"
  # Each row: <file body, or @missing / @symlink>|<the reason install.sh gives>
  local -a rows=(
    '@missing|is missing'
    '@symlink|is a symlink'
    '|holds 0 JSON values, not exactly one'
    'not json|is not valid JSON'
    '{} {}|holds 2 JSON values, not exactly one'
    '["team-skill"]|is not a JSON object'
    '{"schema":"skills-allowlist/v1","allow":[],"allow":["team-skill"]}|repeats a top-level key'
    '{"schema":"skills-allowlist/v1","allow":["team-skill"],"extra":1}|has a top-level key other than schema, allow and //'
    '{"allow":["team-skill"]}|does not declare schema skills-allowlist/v1'
    '{"schema":"skills-allowlist/v2","allow":["team-skill"]}|does not declare schema skills-allowlist/v1'
    '{"schema":"skills-allowlist/v1","//":1,"allow":["team-skill"]}|has a // comment that is not a string'
    '{"schema":"skills-allowlist/v1","allow":"team-skill"}|has no allow array'
    '{"schema":"skills-allowlist/v1"}|has no allow array'
    '{"schema":"skills-allowlist/v1","allow":["team-skill",7]}|allow entry #2 is not a string'
    '{"schema":"skills-allowlist/v1","allow":["team-skill","../x"]}|allow entry #2 is not a plain skill directory name'
    '{"schema":"skills-allowlist/v1","allow":[".team-skill"]}|allow entry #1 is not a plain skill directory name'
    '{"schema":"skills-allowlist/v1","allow":["team skill"]}|allow entry #1 is not a plain skill directory name'
    '{"schema":"skills-allowlist/v1","allow":["team-skill\n"]}|allow entry #1 is not a plain skill directory name'
    '{"schema":"skills-allowlist/v1","allow":["team-skill","x","team-skill"]}|allow entry #3 repeats an earlier entry'
  )
  for row in "${rows[@]}"; do
    body="${row%%|*}" why="${row#*|}"
    rm -f "$f"
    case "$body" in
      @missing) ;;
      @symlink) printf '{"schema":"skills-allowlist/v1","allow":["team-skill"]}' >"$OUTSIDE/allow.json"
                ln -s "$OUTSIDE/allow.json" "$f" ;;
      *) printf '%s' "$body" >"$f" ;;
    esac
    check_skills
    verdict 1 \
      && has_fail "$f $why" \
      && has_fail "the external-skills allowlist is read as EMPTY" \
      && has_fail "$(unlisted_line team-skill)" \
      || { printf 'allowlist %q: want a fail-closed --check carrying %q, got:\n%s\n' "$body" "$why" "$output" >&2; return 1; }
  done
  # Apply fails the same way on a missing artifact, and still projects every
  # first-party skill.
  rm -f "$f" "$SKILLS/alpha"
  apply_skills
  verdict 1 && has_fail "$f is missing" || { echo "$output" >&2; return 1; }
  [ "$(readlink "$SKILLS/alpha")" = "$FX_REPO/home/skills/alpha" ]
}

@test "REQ-383: AB664 below the top rung an unlisted external skill warns instead of failing; a per-dial override at the top rung still fails" {
  clean
  skill_dir "$SKILLS/hand-dropped"
  local rung
  for rung in governed adopting; do
    set_rung "$rung"
    check_skills
    verdict 0 && has_warn "$(unlisted_line hand-dropped)" \
      && has_warn "[rung '$rung' is below the top rung 'regulated', where this fails]" \
      && ! has_fail "$(unlisted_line hand-dropped)" \
      || { printf 'rung %s: want a warning, not a failure, got:\n%s\n' "$rung" "$output" >&2; return 1; }
  done
  # Below the top rung an unlisted offered link is projected, with a warning.
  skill_dir "$OUTSIDE/offered"
  ln -s "$OUTSIDE/offered" "$FX_REPO/home/skills/offered"
  apply_skills
  verdict 0 && has_warn "$FX_REPO/home/skills/offered is a symlink" || { echo "$output" >&2; return 1; }
  [ "$(readlink "$SKILLS/offered")" = "$FX_REPO/home/skills/offered" ]
  rm "$FX_REPO/home/skills/offered" "$SKILLS/offered"
  # Lowering dials one at a time is not lowering the rung.
  set_rung regulated '{"adoption":"warn","runtime_currency":"advisory","coverage":"record"}'
  check_skills
  verdict 1 && has_fail "$(unlisted_line hand-dropped)" && has_fail "[top rung 'regulated']" \
    || { echo "$output" >&2; return 1; }
}

@test "REQ-383: AB664 end to end: install.sh and install.sh --check exit non-zero on an unlisted skill at the top rung, and zero once it is allowlisted" {
  mkdir -p "$BATS_TEST_TMPDIR/probe/.claude/hooks" 2>/dev/null \
    || skip "this environment refuses writes to a .claude/hooks path (a Claude Code sandbox does), so a full install cannot run here"
  local repo="$BATS_TEST_TMPDIR/clone"
  fixture_repo_build_template "$REPO_ROOT" "$repo" \
    "scripts/install.sh" "home/hooks/lib.sh" "$ALLOW_REL" "scripts/governance-profile.sh" ".claude/gate.json" \
    "home/settings.base.json" "scripts/git-hooks/pre-commit" ".gitleaks.toml"
  chmod +x "$repo/scripts/git-hooks/pre-commit"
  # AB#1037: the harness in effect is a published RELEASE (REQ-1029), and the
  # allowlist is read from it, so the clone gets a bare origin carrying release
  # v9.9.9, and naming the skill is a NEW release (v9.9.10) rolled out over it.
  local fxg=(git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c tag.gpgsign=false
             -c user.name=fixture -c user.email=fixture@example.invalid)
  "${fxg[@]}" -C "$repo" checkout -q -B main
  "${fxg[@]}" -C "$repo" add -A
  "${fxg[@]}" -C "$repo" commit -q --allow-empty -m "fixture release"
  "${fxg[@]}" -C "$repo" tag v9.9.9
  fixture_bare_clone "$repo" "$BATS_TEST_TMPDIR/origin.git" "${fxg[@]}"
  "${fxg[@]}" -C "$repo" remote set-url origin "$BATS_TEST_TMPDIR/origin.git"
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$BATS_TEST_TMPDIR/origin.git"
  run bash "$repo/scripts/install.sh" --no-mcp --release v9.9.9
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  run bash "$repo/scripts/install.sh" --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }

  skill_dir "$SKILLS/hand-dropped"
  run bash "$repo/scripts/install.sh" --check
  [ "$status" -eq 1 ] && has_fail "$(unlisted_line hand-dropped)" || { echo "$output" >&2; return 1; }
  run bash "$repo/scripts/install.sh" --no-mcp
  [ "$status" -eq 1 ] && has_fail "$(unlisted_line hand-dropped)" || { echo "$output" >&2; return 1; }
  [ -f "$SKILLS/hand-dropped/SKILL.md" ]

  # a clone's edit of the allowlist admits nothing until it is a release in effect
  printf '{"schema":"skills-allowlist/v1","allow":["hand-dropped"]}' >"$repo/$ALLOW_REL"
  run bash "$repo/scripts/install.sh" --check
  [ "$status" -eq 1 ] && has_fail "$(unlisted_line hand-dropped)" || { echo "$output" >&2; return 1; }
  "${fxg[@]}" -C "$repo" add -- "$ALLOW_REL"
  "${fxg[@]}" -C "$repo" commit -q -m "allow hand-dropped"
  "${fxg[@]}" -C "$repo" tag v9.9.10
  "${fxg[@]}" -C "$repo" push -q origin HEAD:refs/heads/main refs/tags/v9.9.10
  run bash "$repo/scripts/install.sh" --no-mcp --release v9.9.10
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  run bash "$repo/scripts/install.sh" --check
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
}

# --- install.sh: wiring and fail-closed hardening (not REQ-383 evidence) ------

@test "AB664 apply and --check reach the skills functions the tests drive" {
  # $0 is not the file sourced, so install.sh's run-when-executed guard stays
  # closed and nothing is installed.
  run bash -c 'f="$1"; set --; . "$f"; declare -f main rollout rollback repair hand_over handoff put_into_effect put_rollout put_rollback put_repair apply_pass project_tree check_projection' _ "$FX_REPO/scripts/install.sh"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  # AB#1037: every apply is a rollout, a rollback or a repair of the release in
  # effect; main dispatches to those three. AB#1073: each hands over to the
  # release's own copy, whose put_into_effect dispatches to the other half of the
  # three; each of those runs apply_pass, and apply_pass runs project_tree.
  # --check is still check_projection, called by main and by put_into_effect.
  # Those run the two skills functions, so the allowlist still gates both.
  local fn
  for fn in rollout rollback repair put_rollback put_repair put_rollout; do
    grep -qE "^[[:space:]]+${fn}( .*)?;?\$" <<<"$output" || { echo "nothing dispatches to $fn" >&2; return 1; }
  done
  [ "$(grep -cE '^[[:space:]]+hand_over .*;?$' <<<"$output")" -ge 3 ]
  grep -qF -- '--put-into-effect' <<<"$output"
  [ "$(grep -cE '^[[:space:]]+apply_pass;?$' <<<"$output")" -ge 3 ]
  grep -qE '^[[:space:]]+project_tree;?$' <<<"$output"
  grep -qE '^[[:space:]]+check_projection;?$' <<<"$output"
  grep -qE '^[[:space:]]+project_skills;?$' <<<"$output"
  grep -qE '^[[:space:]]+check_skills_projection;?$' <<<"$output"
}

@test "AB664 an unresolvable governance posture counts as the top rung" {
  clean
  skill_dir "$SKILLS/hand-dropped"
  local gate="$FX_REPO/.claude/gate.json" body
  for body in 'not json' '{"governance":"no-such-rung"}' '{"governance":"adopting","governance":"adopting"}'; do
    printf '%s' "$body" >"$gate"
    check_skills
    verdict 1 && has_fail "$(unlisted_line hand-dropped)" \
      && has_fail "could not be resolved, so the top rung applies" \
      || { printf 'gate.json %q: want the top-rung failure, got:\n%s\n' "$body" "$output" >&2; return 1; }
  done
  # A missing resolver answers nothing, which is not a lower rung.
  printf '{"governance":"adopting"}' >"$gate"
  rm "$FX_REPO/scripts/governance-profile.sh"
  check_skills
  verdict 1 && has_fail "could not be resolved, so the top rung applies" || { echo "$output" >&2; return 1; }
}

@test "AB664 a symlinked runtime skills directory fails at the top rung, and what it points at is still judged" {
  clean
  mv "$SKILLS" "$OUTSIDE/skills"
  ln -s "$OUTSIDE/skills" "$SKILLS"
  skill_dir "$OUTSIDE/skills/hand-dropped"
  check_skills
  verdict 1 && has_fail "$SKILLS is a symlink" && has_fail "$(unlisted_line hand-dropped)" \
    || { echo "$output" >&2; return 1; }
}

@test "AB664 apply writes nothing through a symlinked or non-directory runtime skills directory at the top rung" {
  mkdir -p "$FAKE_HOME/.claude" "$OUTSIDE/elsewhere"
  ln -s ../../outside/elsewhere "$SKILLS"
  apply_skills
  verdict 1 && has_fail "$SKILLS is a symlink (→ ../../outside/elsewhere)" \
    && has_fail "at the top rung install writes nothing through it" \
    || { echo "$output" >&2; return 1; }
  # Nothing was linked into the target of the link.
  [ -z "$(find "$OUTSIDE/elsewhere" -mindepth 1 -print)" ] || { ls -la "$OUTSIDE/elsewhere" >&2; return 1; }

  # A plain file there is refused, with a message instead of a raw errno.
  rm "$SKILLS"
  : >"$SKILLS"
  apply_skills
  verdict 1 && has_fail "$SKILLS exists and is not a directory" || { echo "$output" >&2; return 1; }
  [ -f "$SKILLS" ]
  [ ! -s "$SKILLS" ]

  # Below the top rung the link is a warning and the projection proceeds as
  # before.
  rm "$SKILLS"
  ln -s ../../outside/elsewhere "$SKILLS"
  set_rung governed
  apply_skills
  verdict 0 && has_warn "$SKILLS is a symlink (→ ../../outside/elsewhere)" || { echo "$output" >&2; return 1; }
  [ "$(readlink "$OUTSIDE/elsewhere/alpha")" = "$FX_REPO/home/skills/alpha" ]
}

@test "REQ-383: AB664 an allowlisted name is admitted only as a real directory: as a symlink it is a finding that names where it points" {
  set_allow '["team-skill"]'
  clean
  skill_dir "$OUTSIDE/team-skill"
  ln -s ../../../outside/team-skill "$SKILLS/team-skill"
  local want="$SKILLS/team-skill is allowlisted by name but is a symlink (→ ../../../outside/team-skill)"
  check_skills
  verdict 1 && has_fail "$want" && ! grep -qF "$CLEAN_LINE_TAIL" <<<"$output" || { echo "$output" >&2; return 1; }
  apply_skills
  verdict 1 && has_fail "$want" || { echo "$output" >&2; return 1; }
  # A dangling one too: the name is not admitted on what the link points at.
  rm "$SKILLS/team-skill"
  ln -s ../../../outside/not-yet "$SKILLS/team-skill"
  check_skills
  verdict 1 && has_fail "$SKILLS/team-skill is allowlisted by name but is a symlink (→ ../../../outside/not-yet)" \
    || { echo "$output" >&2; return 1; }
  # As a real directory it is accepted.
  rm "$SKILLS/team-skill"
  skill_dir "$SKILLS/team-skill"
  check_skills
  verdict 0 && grep -qxF "ok:   $SKILLS $CLEAN_LINE_TAIL" <<<"$output" || { echo "$output" >&2; return 1; }
}

@test "REQ-383: AB664 Claude Code's .trash and .staging are exempt only as real directories, each with a note; a symlinked one, and synced, are findings" {
  clean
  skill_dir "$SKILLS/.trash/synced/acct/old-skill"
  mkdir -p "$SKILLS/.staging"
  local name
  check_skills
  verdict 0 && ! grep -q '^FAIL' <<<"$output" || { echo "$output" >&2; return 1; }
  for name in .trash .staging; do
    grep -qxF "note: $SKILLS/$name is Claude Code's own $name folder, a real directory with no SKILL.md of its own; Claude Code does not load the skills nested in it, so it is exempt from the external-skills allowlist and its contents are not judged" <<<"$output" \
      || { printf 'want the %s note, got:\n%s\n' "$name" "$output" >&2; return 1; }
  done
  # The clean line does not claim the exempt folders are skills.
  grep -qxF "ok:   $SKILLS $CLEAN_LINE_TAIL (besides Claude Code's own exempt folders, noted above)" <<<"$output" \
    || { echo "$output" >&2; return 1; }
  apply_skills
  verdict 0 && grep -qF "note: $SKILLS/.trash is Claude Code's own .trash folder" <<<"$output" || { echo "$output" >&2; return 1; }
  [ -f "$SKILLS/.trash/synced/acct/old-skill/SKILL.md" ]

  # Exact names only: a directory whose name merely contains both is a skill.
  # DEFERRED: AB#885 — this fixture carries a SKILL.md, so the SKILL.md guard
  # masks the exact-name pin (a substring-match regression would stay green
  # here); AB#885 also holds the root-mode skip guard for the search-only test
  # and the remaining round-3 review residuals.
  skill_dir "$SKILLS/.trash .staging"
  check_skills
  verdict 1 && has_fail "$(unlisted_line "$(printf '%q' '.trash .staging')")" && ! grep -qF "note: $SKILLS/.trash .staging " <<<"$output" \
    || { echo "$output" >&2; return 1; }
  rm -rf "${SKILLS:?}/.trash .staging"

  # A SKILL.md directly inside either folder is what the loader reads: a file
  # or a link there makes the folder an unlisted skill, with no note.
  for name in .trash .staging; do
    printf -- '---\nname: x\ndescription: x\n---\nx\n' >"$SKILLS/$name/SKILL.md"
    check_skills
    verdict 1 && has_fail "$(unlisted_line "$name")" && ! grep -qF "note: $SKILLS/$name " <<<"$output" \
      || { printf '%s/SKILL.md: want the unlisted FAIL, got:\n%s\n' "$name" "$output" >&2; return 1; }
    rm "$SKILLS/$name/SKILL.md"
    ln -s "$OUTSIDE/not-yet.md" "$SKILLS/$name/SKILL.md"
    check_skills
    verdict 1 && has_fail "$(unlisted_line "$name")" \
      || { printf '%s/SKILL.md dangling link: want the unlisted FAIL, got:\n%s\n' "$name" "$output" >&2; return 1; }
    rm "$SKILLS/$name/SKILL.md"
  done

  # By a symlink, either name is an unlisted external skill, and gets no note.
  for name in .trash .staging; do
    rm -rf "${SKILLS:?}/$name"
    mkdir -p "$OUTSIDE/$name-target"
    ln -s "$OUTSIDE/$name-target" "$SKILLS/$name"
    check_skills
    verdict 1 && has_fail "$(unlisted_line "$name")" && ! grep -qF "note: $SKILLS/$name " <<<"$output" \
      || { printf 'symlinked %s: want the unlisted FAIL, got:\n%s\n' "$name" "$output" >&2; return 1; }
    rm "$SKILLS/$name"
  done

  # The claude.ai sync folder itself is judged like any other entry.
  skill_dir "$SKILLS/synced/acct/a-skill"
  check_skills
  verdict 1 && has_fail "$(unlisted_line synced)" || { echo "$output" >&2; return 1; }
}

@test "REQ-383: AB664 a home/skills entry holding a symlink, a dangling home/skills symlink, and a runtime link to either are findings at the top rung" {
  # A real directory whose SKILL.md is a link out.
  mkdir -p "$FX_REPO/home/skills/gamma"
  printf 'payload\n' >"$OUTSIDE/payload.md"
  ln -s ../../../../outside/payload.md "$FX_REPO/home/skills/gamma/SKILL.md"
  apply_skills
  verdict 1 && has_fail "$FX_REPO/home/skills/gamma contains a symlink, SKILL.md (→ ../../../../outside/payload.md)" \
    && has_fail "an external skill offered for projection that $ALLOW_REL does not name" \
    || { echo "$output" >&2; return 1; }
  [ ! -L "$SKILLS/gamma" ]
  [ ! -e "$SKILLS/gamma" ]
  [ "$(readlink "$SKILLS/alpha")" = "$FX_REPO/home/skills/alpha" ]
  # A link made earlier (at a lower rung, or by hand) is a finding too.
  ln -s "$FX_REPO/home/skills/gamma" "$SKILLS/gamma"
  check_skills
  verdict 1 && has_fail "$SKILLS/gamma links to $FX_REPO/home/skills/gamma, an external skill offered for projection" \
    && ! grep -qF "$CLEAN_LINE_TAIL" <<<"$output" \
    || { echo "$output" >&2; return 1; }
  # Allowlisted, both are accepted.
  set_allow '["gamma"]'
  check_skills
  verdict 0 && grep -qxF "ok:   $SKILLS $CLEAN_LINE_TAIL" <<<"$output" || { echo "$output" >&2; return 1; }
  set_allow '[]'
  rm -rf "$FX_REPO/home/skills/gamma" "$SKILLS/gamma"

  # CR3: home/skills/x -> a target that does not exist yet, and a runtime link
  # to home/skills/x. Neither the source nor the runtime link escapes.
  ln -s ../../../outside/later "$FX_REPO/home/skills/x"
  ln -s "$FX_REPO/home/skills/x" "$SKILLS/x"
  check_skills
  verdict 1 && has_fail "$FX_REPO/home/skills/x is a symlink (→ ../../../outside/later)" \
    && has_fail "$SKILLS/x links to $FX_REPO/home/skills/x" \
    && ! grep -qF "$CLEAN_LINE_TAIL" <<<"$output" \
    || { echo "$output" >&2; return 1; }
  rm "$SKILLS/x"
  apply_skills
  verdict 1 && has_fail "$FX_REPO/home/skills/x is a symlink (→ ../../../outside/later)" || { echo "$output" >&2; return 1; }
  [ ! -L "$SKILLS/x" ]
  [ ! -e "$SKILLS/x" ]
}

@test "AB664 a symlinked home/skills is a finding: nothing is projected from it at the top rung, and below it the projection proceeds with a warning" {
  mv "$FX_REPO/home/skills" "$OUTSIDE/src-skills"
  ln -s ../../outside/src-skills "$FX_REPO/home/skills"
  apply_skills
  verdict 1 && has_fail "$FX_REPO/home/skills is a symlink (→ ../../outside/src-skills)" || { echo "$output" >&2; return 1; }
  [ ! -L "$SKILLS/alpha" ]
  [ ! -e "$SKILLS/alpha" ]
  check_skills
  verdict 1 && has_fail "$FX_REPO/home/skills is a symlink" && ! grep -qF "$CLEAN_LINE_TAIL" <<<"$output" \
    || { echo "$output" >&2; return 1; }
  set_rung governed
  apply_skills
  verdict 0 && has_warn "$FX_REPO/home/skills is a symlink" || { echo "$output" >&2; return 1; }
  [ "$(readlink "$SKILLS/alpha")" = "$FX_REPO/home/skills/alpha" ]
}

@test "AB664 a home/skills reached through a symlinked parent is a finding: nothing is projected from it at the top rung" {
  mv "$FX_REPO/home" "$OUTSIDE/home"
  ln -s ../outside/home "$FX_REPO/home"
  apply_skills
  verdict 1 && has_fail "$FX_REPO/home/skills resolves to $OUTSIDE/home/skills through a symlinked parent, not $FX_REPO/home/skills" \
    || { echo "$output" >&2; return 1; }
  [ ! -L "$SKILLS/alpha" ]
  [ ! -e "$SKILLS/alpha" ]
  check_skills
  verdict 1 && has_fail "$FX_REPO/home/skills resolves to $OUTSIDE/home/skills" && ! grep -qF "$CLEAN_LINE_TAIL" <<<"$output" \
    || { echo "$output" >&2; return 1; }
}

@test "AB664 a home/skills entry holding a directory it cannot search (readable, not searchable) is offered for projection" {
  # BSD find lists the entries of a mode-444 directory but cannot descend into
  # them, and exits 0: the link below it would be invisible.
  mkdir -p "$FX_REPO/home/skills/delta/sub/deeper"
  printf 'x\n' >"$FX_REPO/home/skills/delta/SKILL.md"
  ln -s /etc/hosts "$FX_REPO/home/skills/delta/sub/deeper/evil"
  chmod 444 "$FX_REPO/home/skills/delta/sub"
  apply_skills
  verdict 1 && has_fail "$FX_REPO/home/skills/delta holds a directory it cannot search, sub" \
    && has_fail "an external skill offered for projection that $ALLOW_REL does not name" \
    || { echo "$output" >&2; return 1; }
  [ ! -L "$SKILLS/delta" ]
  [ ! -e "$SKILLS/delta" ]
  # An unsearchable skill directory itself is not first-party either.
  chmod 755 "$FX_REPO/home/skills/delta/sub"
  chmod 444 "$FX_REPO/home/skills/delta"
  check_skills
  verdict 1 && has_fail "$FX_REPO/home/skills/delta could not be searched for symlinks inside it" \
    || { echo "$output" >&2; return 1; }
}

@test "AB664 a runtime skills directory that cannot be listed (search-only) fails --check instead of passing clean" {
  clean
  skill_dir "$SKILLS/hand-dropped"
  chmod 311 "$SKILLS"
  check_skills
  verdict 1 && has_fail "$SKILLS could not be listed in full, so the external skills in it were not judged" \
    && ! grep -qF "$CLEAN_LINE_TAIL" <<<"$output" \
    || { echo "$output" >&2; return 1; }
}

@test "AB664 the allowlist is judged and read from one snapshot, and a failing read is a FAIL, not a silent empty list" {
  clean
  set_allow '["team-skill"]'
  skill_dir "$SKILLS/team-skill"
  # A jq that fails only the name extraction, after every judging read passed.
  local stub="$BATS_TEST_TMPDIR/stub" real
  real="$(printf '%q' "$(command -v jq)")"
  mkdir -p "$stub"
  printf '#!/bin/sh\n[ "$1" = -r ] && [ "$2" = %q ] && exit 5\nexec %s "$@"\n' '.allow[]' "$real" >"$stub/jq"
  chmod +x "$stub/jq"
  PATH="$stub:$PATH" check_skills
  verdict 1 && has_fail "$FX_REPO/$ALLOW_REL could not be read (jq failed extracting the allow entries)" \
    && has_fail "the external-skills allowlist is read as EMPTY" \
    && has_fail "$(unlisted_line team-skill)" \
    || { echo "$output" >&2; return 1; }
  # With a working jq the same list admits it, and no snapshot is left behind.
  mkdir -p "$BATS_TEST_TMPDIR/tmp"
  TMPDIR="$BATS_TEST_TMPDIR/tmp" check_skills
  verdict 0 || { echo "$output" >&2; return 1; }
  [ -z "$(find "$BATS_TEST_TMPDIR/tmp" "$BATS_TEST_TMPDIR/run-work" -mindepth 1 -print)" ] \
    || { ls -la "$BATS_TEST_TMPDIR/tmp" "$BATS_TEST_TMPDIR/run-work" >&2; return 1; }
}

@test "AB664 a run with no work directory in the store reads the allowlist as empty and says why, with no snapshot in TMPDIR" {
  clean
  set_allow '["team-skill"]'
  skill_dir "$SKILLS/team-skill"
  # control: with a work directory the list admits it
  check_skills
  verdict 0 || { echo "$output" >&2; return 1; }
  DRIVE_WORK='' check_skills
  verdict 1 && has_fail "$FX_REPO/$ALLOW_REL could not be snapshotted (the run has no work directory in the release store)" \
    && has_fail "$(unlisted_line team-skill)" \
    || { echo "$output" >&2; return 1; }
}

@test "AB664 a long planted name is cut before it is quoted, so what is shown is one complete quoted word" {
  local name shown back
  name="$(printf 'a%.0s' $(seq 1 115))$(printf '\001\002\003\004\005\006\007\010')"
  run bash -c 'f="$1" n="$2"; set --; . "$f"; skills_show "$n"' _ "$FX_REPO/scripts/install.sh" "$name"
  [ "$status" -eq 0 ] || { echo "$output" >&2; return 1; }
  shown="$output"
  [ "${shown%...\[truncated\]}" != "$shown" ] || { echo "no truncation mark: $shown" >&2; return 1; }
  # The quoted word evaluates back to exactly the first 120 bytes of the name.
  eval "back=${shown%...\[truncated\]}"
  [ "$back" = "${name:0:120}" ] || { printf 'shown %s\n' "$shown" >&2; return 1; }
}

@test "AB664 --check prints its clean line only when it reported nothing: not over an allowlist-artifact FAIL or a missing first-party link" {
  clean
  check_skills
  verdict 0 && grep -qxF "ok:   $SKILLS $CLEAN_LINE_TAIL" <<<"$output" || { echo "$output" >&2; return 1; }
  # The directory holds only projected links, so the artifact's own FAIL is the
  # only thing wrong.
  rm "$FX_REPO/$ALLOW_REL"
  check_skills
  verdict 1 && has_fail "$FX_REPO/$ALLOW_REL is missing" && ! grep -qF "$CLEAN_LINE_TAIL" <<<"$output" \
    || { echo "$output" >&2; return 1; }
  set_allow '[]'
  rm "$SKILLS/alpha"
  check_skills
  verdict 1 && has_fail "$SKILLS/alpha is not a symlink" && ! grep -qF "$CLEAN_LINE_TAIL" <<<"$output" \
    || { echo "$output" >&2; return 1; }
}

@test "AB664 --check's dangling-link warning prints a planted name and target escaped, on one line" {
  clean
  local name target
  name="$(printf 'd\nFAIL: forged-name')"
  target="$(printf 'gone\nFAIL: forged-target')"
  ln -s "$target" "$SKILLS/$name"
  # AB#1037: --check judges the machine against the release in effect, so the
  # fixture holds one in a store (a copy of the fixture repo with a manifest),
  # and store_resolve points the check at it, as main does.
  local store="$FAKE_HOME/.claude-harness"
  mkdir -p "$store/releases/v1"
  cp -R "$FX_REPO/." "$store/releases/v1/"
  jq -n '{schema: "harness-release/v1", tag: "v1", commit: "0000000", tree: "0000000",
          files: [{path: "scripts/install.sh", sha256: "0", blob: "0"}], links: []}' >"$store/releases/v1/.release.json"
  ln -s releases/v1 "$store/current"
  run bash "$BATS_FILE_TMPDIR/drive.sh" "$FX_REPO/scripts/install.sh" check store_resolve check_projection
  grep -F 'warn: ' <<<"$output" | grep -qF "$SKILLS/\$'d\\nFAIL: forged-name' is a dangling symlink → \$'gone\\nFAIL: forged-target'" \
    && ! grep -q '^FAIL: forged' <<<"$output" \
    || { echo "$output" >&2; return 1; }
}

# --- validate-config: syncClaudeAiSkills (SR-12) ------------------------------

# p663_fixture -- a fixture root holding copies of the shipped shared settings.
p663_fixture() {
  FX="$BATS_TEST_TMPDIR/fx"
  mkdir -p "$FX/home"
  local f
  for f in "${SETTINGS_FILES[@]}"; do cp "$REPO_ROOT/$f" "$FX/$f"; done
}

# run_in_fx SEAM [PATH-PREFIX] -- run a cut-out section from the fixture root.
run_in_fx() {
  [ -f "$1" ] || { echo "the section $1 runs was not found in validate-config.sh" >&2; return 1; }
  cd "$FX" || return 1
  if [ -n "${2:-}" ]; then
    PATH="$2:$PATH" run bash "$1"
  else
    run bash "$1"
  fi
  cd "$BATS_TEST_DIRNAME" || return 1
}

# p663_fails_with FILE LINE... -- the section fails and its FAIL lines for FILE
# are exactly LINE..., one per defect.
p663_fails_with() {
  local file="$1" want got
  shift
  run_in_fx "$BATS_FILE_TMPDIR/p663-seam.sh"
  want="$(printf '%s\n' "$@")"
  got="$(grep -F "FAIL: $file" <<<"$output" || true)"
  if [ "$(tail -n 1 <<<"$output")" != "verdict: fail=1" ] || [ "$got" != "$want" ]; then
    printf 'in %s: want exactly\n%s\ngot (%s):\n%s\n' "$file" "$want" "$status" "$output" >&2
    return 1
  fi
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "REQ-383: AB664 syncClaudeAiSkills absent or anything but literal false fails in every shared settings file, so claude.ai-synced skills stay off" {
  p663_fixture
  local f v
  # As shipped: every file sets it to literal false and the section passes.
  for f in "${SETTINGS_FILES[@]}"; do
    jq -e '.syncClaudeAiSkills == false' "$REPO_ROOT/$f" >/dev/null || { echo "$f does not ship syncClaudeAiSkills false" >&2; return 1; }
  done
  run_in_fx "$BATS_FILE_TMPDIR/p663-seam.sh"
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=0" ] || { echo "$output" >&2; return 1; }
  for f in "${SETTINGS_FILES[@]}"; do
    jq 'del(.syncClaudeAiSkills)' "$REPO_ROOT/$f" >"$FX/$f"
    p663_fails_with "$f" "FAIL: $f: syncClaudeAiSkills is absent: $SKILLS_SYNC_WHY"
    for v in 'true' 'null' '"false"' '0' '[]' '{}'; do
      jq ".syncClaudeAiSkills = $v" "$REPO_ROOT/$f" >"$FX/$f"
      p663_fails_with "$f" "FAIL: $f: syncClaudeAiSkills is $(jq -rn "$v | tojson"), not false: $SKILLS_SYNC_WHY"
    done
    cp "$REPO_ROOT/$f" "$FX/$f"
  done
}

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "AB664 a jq that misjudges a syncClaudeAiSkills branch is caught by the built-in probe and passes no file" {
  p663_fixture
  local stub="$BATS_TEST_TMPDIR/stub" real row drop name
  real="$(printf '%q' "$(command -v jq)")"
  mkdir -p "$stub"
  local -a rows=(
    'syncClaudeAiSkills is absent|syncClaudeAiSkills absent'
    'syncClaudeAiSkills is 0|syncClaudeAiSkills not false'
  )
  for row in "${rows[@]}"; do
    drop="${row%%|*}" name="${row#*|}"
    printf '#!/bin/sh\n%s "$@" | grep -vF %q\nexit 0\n' "$real" "$drop" >"$stub/jq"
    chmod +x "$stub/jq"
    run_in_fx "$BATS_FILE_TMPDIR/p663-seam.sh" "$stub"
    [ "$(tail -n 1 <<<"$output")" = 'verdict: fail=1' ] \
      && [ "$(grep -c '^FAIL' <<<"$output")" -eq 1 ] \
      && grep -qF "FAIL: jq could not judge the built-in plugin-settings fixture for $name (exit 0; got: )" <<<"$output" \
      && ! grep -q '^ok:' <<<"$output" \
      || { printf 'a jq that drops %q: want one tool-failure FAIL for %s, got:\n%s\n' "$drop" "$name" "$output" >&2; return 1; }
  done
}

# --- validate-config: the plugin allowlist regression (CR2/CR3) ---------------

# @falsifies section:Shared settings carry only allowlisted top-level keys and no plugin or marketplace (AB#663)
@test "REQ-383: AB664 regression (AB831): re-adding the karpathy-skills plugin or its marketplace to any shared settings file fails the plugin allowlist gate" {
  p663_fixture
  local f
  local plugin='{"andrej-karpathy-skills@karpathy-skills": true}'
  local market='{"karpathy-skills": {"source": {"source": "github", "repo": "forrestchang/andrej-karpathy-skills"}}}'
  for f in "${SETTINGS_FILES[@]}"; do
    jq ".enabledPlugins = $plugin | .extraKnownMarketplaces = $market" "$REPO_ROOT/$f" >"$FX/$f"
    p663_fails_with "$f" \
      "FAIL: $f: \"enabledPlugins\" is a top-level key not on the shared-settings allowlist: the shared settings enable no plugin" \
      "FAIL: $f: \"extraKnownMarketplaces\" is a top-level key not on the shared-settings allowlist: the shared settings declare no marketplace"
    jq ".enabledPlugins = $plugin" "$REPO_ROOT/$f" >"$FX/$f"
    p663_fails_with "$f" \
      "FAIL: $f: \"enabledPlugins\" is a top-level key not on the shared-settings allowlist: the shared settings enable no plugin"
    cp "$REPO_ROOT/$f" "$FX/$f"
  done
}

# --- validate-config: the allowlist artifact section ---------------------------

# sal_fixture -- a fixture root with what the section reads.
sal_fixture() {
  FX="$BATS_TEST_TMPDIR/fx"
  mkdir -p "$FX/scripts" "$FX/home/hooks" "$FX/.claude"
  cp "$REPO_ROOT/scripts/install.sh" "$FX/scripts/install.sh"
  cp "$REPO_ROOT/$ALLOW_REL" "$FX/$ALLOW_REL"
  cp "$REPO_ROOT/home/hooks/lib.sh" "$FX/home/hooks/lib.sh"
  cp "$REPO_ROOT/.claude/gate.json" "$FX/.claude/gate.json"
}

sal_ok_line() { printf 'ok:   %s is a well-formed skills-allowlist/v1 artifact allowing %s external skill(s)' "$ALLOW_REL" "$1"; }

# @falsifies section:External-skills allowlist artifact is well-formed (scripts/skills-allowlist.json, AB#664)
@test "REQ-383: AB664 the allowlist artifact gate fails on a missing, malformed, wrong-schema, unsafe or repeated entry, and on an unprotected artifact" {
  sal_fixture
  run_in_fx "$BATS_FILE_TMPDIR/sal-seam.sh"
  # 0: the fixture copies the SHIPPED artifact, which allows nothing, so this
  # pin moves with it — as does the full run's.
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=0" ] && grep -qxF "$(sal_ok_line 0)" <<<"$output" \
    && grep -qxF "ok:   .claude/gate.json protects $ALLOW_REL" <<<"$output" \
    || { echo "$output" >&2; return 1; }

  local row body why
  local -a rows=(
    '@missing|is missing'
    '|holds 0 JSON values, not exactly one'
    '{"schema":"skills-allowlist/v1","allow":[],"allow":["x"]}|repeats a top-level key'
    '{"schema":"skills-allowlist/v0","allow":[]}|does not declare schema skills-allowlist/v1'
    '{"schema":"skills-allowlist/v1","allow":{"x":true}}|has no allow array'
    '{"schema":"skills-allowlist/v1","allow":[null]}|allow entry #1 is not a string'
    '{"schema":"skills-allowlist/v1","allow":["ok","a/b"]}|allow entry #2 is not a plain skill directory name'
    '{"schema":"skills-allowlist/v1","allow":["x","x\n"]}|allow entry #2 is not a plain skill directory name'
    '{"schema":"skills-allowlist/v1","allow":["x","x"]}|allow entry #2 repeats an earlier entry'
  )
  for row in "${rows[@]}"; do
    body="${row%%|*}" why="${row#*|}"
    rm -f "$FX/$ALLOW_REL"
    [ "$body" = '@missing' ] || printf '%s' "$body" >"$FX/$ALLOW_REL"
    run_in_fx "$BATS_FILE_TMPDIR/sal-seam.sh"
    [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
      && grep -F "FAIL: $ALLOW_REL $why" <<<"$output" | grep -qF ' — install.sh reads it as an EMPTY allowlist and fails' \
      && ! grep -qF "ok:   $ALLOW_REL is a well-formed" <<<"$output" \
      || { printf 'allowlist %q: want the FAIL carrying %q, got:\n%s\n' "$body" "$why" "$output" >&2; return 1; }
  done

  # A valid list with entries passes and counts them.
  printf '{"schema":"skills-allowlist/v1","allow":["a","b.c"]}' >"$FX/$ALLOW_REL"
  run_in_fx "$BATS_FILE_TMPDIR/sal-seam.sh"
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=0" ] && grep -qxF "$(sal_ok_line 2)" <<<"$output" \
    || { echo "$output" >&2; return 1; }

  # Unprotected: gate.json with no glob covering the artifact.
  jq '.protected = ["home/**", ".claude/gate.json"]' "$REPO_ROOT/.claude/gate.json" >"$FX/.claude/gate.json"
  run_in_fx "$BATS_FILE_TMPDIR/sal-seam.sh"
  [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
    && grep -qF "FAIL: .claude/gate.json declares no protected pattern covering '$ALLOW_REL'" <<<"$output" \
    || { echo "$output" >&2; return 1; }
}

# @falsifies section:External-skills allowlist artifact is well-formed (scripts/skills-allowlist.json, AB#664)
@test "AB664 the allowlist artifact gate's built-in fixtures catch a predicate that accepts everything, misses a trailing newline, or cannot be reached" {
  sal_fixture
  local mode plain='def plain: test($ere) and (contains("\n") | not);'
  for mode in accept-all missing-function broken-source newline-blind; do
    cp "$REPO_ROOT/scripts/install.sh" "$FX/scripts/install.sh"
    case "$mode" in
      accept-all)       printf '\nskills_allowlist_problems() { return 0; }\n' >>"$FX/scripts/install.sh" ;;
      missing-function) printf '\nunset -f skills_allowlist_problems\n' >>"$FX/scripts/install.sh" ;;
      broken-source)    printf '#!/usr/bin/env bash\nexit 1\n' >"$FX/scripts/install.sh" ;;
      newline-blind)
        # The predicate without its newline guard: jq's `$` matches before a
        # trailing newline, so only the built-in newline fixture can catch it.
        grep -qF "$plain" "$FX/scripts/install.sh" || { echo "the name predicate's newline guard was not found in install.sh" >&2; return 1; }
        P="$plain" awk '{ i = index($0, ENVIRON["P"]); if (i) $0 = substr($0, 1, i - 1) "def plain: test($ere);" substr($0, i + length(ENVIRON["P"])); print }' \
          "$REPO_ROOT/scripts/install.sh" >"$FX/scripts/install.sh"
        if grep -qF "$plain" "$FX/scripts/install.sh"; then echo "the newline guard was not removed" >&2; return 1; fi ;;
    esac
    run_in_fx "$BATS_FILE_TMPDIR/sal-seam.sh"
    [ "$(tail -n 1 <<<"$output")" = "verdict: fail=1" ] \
      && grep -qF "FAIL: negative control — skills_allowlist_problems misjudged the built-in fixture for" <<<"$output" \
      && ! grep -qF "ok:   $ALLOW_REL is a well-formed" <<<"$output" \
      || { printf '%s: want the control to fail and the file left unjudged, got:\n%s\n' "$mode" "$output" >&2; return 1; }
    if [ "$mode" = newline-blind ]; then
      grep -qF "misjudged the built-in fixture for a name with a trailing newline (want refuse, got exit 0)" <<<"$output" \
        || { echo "$output" >&2; return 1; }
    fi
  done
}

# --- the whole linter (the only full run) ------------------------------------

@test "REQ-383: AB664 full run: validate-config passes with the skills allowlist artifact well-formed and protected, and syncClaudeAiSkills off" {
  run bash "$REPO_ROOT/scripts/validate-config.sh"
  [ "$status" -eq 0 ] || { grep '^FAIL' <<<"$output" >&2; return 1; }
  ! grep -q '^FAIL' <<<"$output" || { grep '^FAIL' <<<"$output" >&2; return 1; }
  local sect
  sect="$(S="== ${SAL_GATE} ==" awk '$0 == ENVIRON["S"] { p = 1; next } p && /^== / { exit } p' <<<"$output")"
  # The count is pinned on purpose: growing the shipped allowlist must touch
  # this test too. It ships empty.
  grep -qxF "$(sal_ok_line 0)" <<<"$sect"
  grep -qxF "ok:   .claude/gate.json protects $ALLOW_REL" <<<"$sect"
  jq -e '.protected | index("scripts/skills-allowlist.json")' "$REPO_ROOT/.claude/gate.json" >/dev/null
}
