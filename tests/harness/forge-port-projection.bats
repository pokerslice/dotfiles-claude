#!/usr/bin/env bats
# @verifies REQ-635
#
# AB#639 — an onboarded project must be able to publish through the forge port
# and land through a DECLARED route, with no undeclared substitute.
#
# The gap this closes: /drain's documented port ladder is "scripts/forge/port.sh
# in this repo, else ~/.claude/forge/port.sh", but install.sh never created the
# second rung. An onboarded repo therefore had no port at all — so every drain
# from it either reached back into a canonical dotfiles-claude checkout by
# absolute path or improvised a raw `gh pr create`, which is exactly the
# undeclared substitute path REQ-635 forbids.
#
# Two halves are asserted here:
#   1. PROVISIONING — install.sh projects the port (and only the port) into the
#      runtime, idempotently, and --check fails on drift in that projection.
#   2. DECLARATION  — the integration queue is deliberately NOT projected (it
#      runs the gate of the repo it lands on, so a runtime copy would be a
#      hidden fork), and onboard-project makes the landing route an explicit,
#      recorded decision rather than a per-drain improvisation.
#
# Every install.sh run here goes against a THROWAWAY CLONE, never the real
# checkout: install.sh's git-hooks step writes core.hooksPath with `git config
# --local`, which in a linked worktree lands in the SHARED .git/config — a
# snapshot/restore of that key would race any other test file doing the same.
# A clone has no such shared state. $HOME is faked per test on top of that, so
# nothing ever writes to the real ~/.claude.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
load '../lib/fixture-repo'

SKILL_REL="home/skills/onboard-project/SKILL.md"

setup_file() {
  # Working-tree files are overlaid on the clone's committed state so a
  # fix-in-progress reads green and a regression reads red. The overlay list is
  # verified to be complete by the first test below — a path added to install.sh
  # or the forge port and forgotten here would otherwise test the COMMITTED
  # version and pass forever.
  fixture_repo_build_template "$REPO_ROOT" "${BATS_FILE_TMPDIR}/template" \
    "scripts/install.sh" "home/hooks/lib.sh" "scripts/forge" "scripts/git-hooks/pre-commit" \
    ".gitleaks.toml" "templates" "$SKILL_REL"
  chmod +x "${BATS_FILE_TMPDIR}/template/scripts/git-hooks/pre-commit"
  # AB#1037: the harness in effect is a published RELEASE (REQ-1029), so every
  # install here is `install.sh --release $REL` from the throwaway clone, whose
  # bare origin carries the tag. The release is cut in the template, before any
  # test mutates a scratch copy, and a test that needs a different source tree
  # cuts a new release (cut_release).
  fx_git -C "${BATS_FILE_TMPDIR}/template" checkout -q -B main
  fx_git -C "${BATS_FILE_TMPDIR}/template" add -A
  fx_git -C "${BATS_FILE_TMPDIR}/template" commit -q --allow-empty -m "fixture release"
  fx_git -C "${BATS_FILE_TMPDIR}/template" tag "$REL"
}

REL=v9.9.9
fx_git() {
  git -c core.hooksPath=/dev/null -c commit.gpgsign=false -c tag.gpgsign=false \
      -c user.name=fixture -c user.email=fixture@example.invalid "$@"
}

# cut_release <tag> <path...> -- commit the given scratch-repo paths as a new
# release and publish it (the tag and the default branch's tip) to the origin.
cut_release() {
  local tag="$1"; shift
  fx_git -C "$SCRATCH_REPO" add -- "$@"
  fx_git -C "$SCRATCH_REPO" commit -q -m "release $tag"
  fx_git -C "$SCRATCH_REPO" tag "$tag"
  fx_git -C "$SCRATCH_REPO" push -q origin HEAD:refs/heads/main "refs/tags/$tag"
}

setup() {
  # Spelled physically, like SCRATCH_PARENT below: macOS's $TMPDIR ends in '/',
  # so the raw mktemp path reads ".../T//forge-…", and the installer names the
  # store with repeated slashes collapsed — a link-text compare against
  # "$STORE/current/…" must not depend on how $TMPDIR happens to be spelled.
  FAKE_HOME="$(mktemp -d "${TMPDIR:-/tmp}/forge-port-projection-fake-home.XXXXXX")"; FAKE_HOME="$(cd -P "$FAKE_HOME" && pwd)"
  export HOME="$FAKE_HOME"
  fixture_installer_env
  SCRATCH_PARENT="$(mktemp -d "${TMPDIR:-/tmp}/forge-port-projection-scratch-parent.XXXXXX")"; SCRATCH_PARENT="$(cd -P "$SCRATCH_PARENT" && pwd)"
  SCRATCH_REPO="$SCRATCH_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$SCRATCH_REPO"
  fixture_bare_clone "${BATS_FILE_TMPDIR}/template" "$SCRATCH_PARENT/origin.git" fx_git
  fx_git -C "$SCRATCH_REPO" remote set-url origin "$SCRATCH_PARENT/origin.git"
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$SCRATCH_PARENT/origin.git"
  FORGE_DIR="$FAKE_HOME/.claude/forge"
  STORE="$FAKE_HOME/.claude-harness"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && fixture_rm_rf "$FAKE_HOME"
  [ -n "${SCRATCH_PARENT:-}" ] && rm -rf "$SCRATCH_PARENT"
  true
}

install_scratch() {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
}

# --- 1. provisioning ---------------------------------------------------------

@test "REQ-635: the fixture overlays the working-tree install.sh and forge port (control)" {
  # Negative control for this file's own setup: without it, every assertion
  # below could be silently exercising the last COMMITTED install.sh.
  cmp "$SCRATCH_REPO/scripts/install.sh" "$REPO_ROOT/scripts/install.sh"
  cmp "$SCRATCH_REPO/scripts/forge/port.sh" "$REPO_ROOT/scripts/forge/port.sh"
  cmp "$SCRATCH_REPO/$SKILL_REL" "$REPO_ROOT/$SKILL_REL"
}

@test "REQ-635: install.sh projects the forge port into the runtime" {
  install_scratch

  [ -d "$FORGE_DIR" ]
  [ ! -L "$FORGE_DIR" ]

  # The dispatcher, its config loader, the shared lib, and every adapter — each
  # a symlink resolving to the source file, not a copy.
  local f
  for f in port.sh load-config.sh lib.sh github.sh azuredevops.sh mock.sh; do
    [ -L "$FORGE_DIR/$f" ]
    # AB#1037: through the release store's `current`, never back into the clone
    [ "$(readlink "$FORGE_DIR/$f")" = "$STORE/current/scripts/forge/$f" ]
    [ -e "$FORGE_DIR/$f" ]
  done
}

@test "REQ-635: the projected port actually dispatches, so an onboarded repo can publish through it" {
  # A symlink that exists is not a usable port: port.sh resolves its adapters,
  # its loader and its lib RELATIVE TO ITSELF, so the projection is only correct
  # if a real operation runs end-to-end through the runtime copy. Uses the
  # offline mock adapter, and a forge.env outside any repo — the shape an
  # onboarded project has: coordinates of its own, port from the runtime.
  install_scratch

  local proj="$FAKE_HOME/project"
  mkdir -p "$proj"
  printf 'FORGE_PLATFORM=mock\n' >"$proj/forge.env"

  run env FORGE_CONFIG="$proj/forge.env" FORGE_MOCK_STATE="$proj/state.json" \
    bash "$FORGE_DIR/port.sh" get_capability native_merge_queue
  [ "$status" -eq 0 ]
  [ -n "$output" ]

  # …and an unknown platform still fails closed through the projected port,
  # listing the adapters it found in the RUNTIME directory. This is what proves
  # the adapter enumeration resolves through the projection rather than silently
  # finding nothing (an empty adapter set would also "fail closed", vacuously).
  printf 'FORGE_PLATFORM=nosuchhost\n' >"$proj/bad.env"
  run env FORGE_CONFIG="$proj/bad.env" bash "$FORGE_DIR/port.sh" get_capability native_merge_queue
  [ "$status" -ne 0 ]
  [[ "$output" == *"No forge adapter"* ]]
  [[ "$output" == *"github"* ]]
  [[ "$output" == *"azuredevops"* ]]
  [[ "$output" == *"mock"* ]]
}

@test "REQ-635: the forge projection is idempotent and --check passes afterwards" {
  install_scratch
  local before after
  before="$(cd "$FORGE_DIR" && find . | LC_ALL=C sort && ls -l | LC_ALL=C sort)"

  install_scratch
  after="$(cd "$FORGE_DIR" && find . | LC_ALL=C sort && ls -l | LC_ALL=C sort)"
  [ "$before" = "$after" ]

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -eq 0 ]
  [[ "$output" == *"carries only the projected forge port"* ]]
}

@test "REQ-635: install.sh --dry-run does not create the forge projection" {
  # with no store it names the projection among the changes, and creates none (AB#1056)
  rm -rf "$CLAUDE_HARNESS_STORE"
  run bash "$SCRATCH_REPO/scripts/install.sh" --dry-run --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  [[ "$output" == *"forge-port file of $REL in "*"/.claude/forge"* ]]
  [ ! -e "$CLAUDE_HARNESS_STORE" ]
  [ ! -e "$FAKE_HOME/.claude" ]
  # with one, its origin pinned, it runs
  fixture_pin_origin "$CLAUDE_HARNESS_STORE" "$SCRATCH_PARENT/origin.git"
  run bash "$SCRATCH_REPO/scripts/install.sh" --dry-run --no-mcp --release "$REL"
  [ "$status" -eq 0 ]
  [ ! -e "$FAKE_HOME/.claude" ]
}

# --- --check detects drift in the new projection -----------------------------

@test "REQ-635: --check fails when a projected forge file is deleted" {
  install_scratch
  rm "$FORGE_DIR/github.sh"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  [[ "$output" == *"github.sh is not a symlink"* ]]
}

@test "REQ-635: --check fails when a projected forge file is repointed at something else" {
  install_scratch
  local decoy="$FAKE_HOME/decoy.sh"
  printf '#!/usr/bin/env bash\n_adapter_land_proposal() { :; }\n' >"$decoy"
  ln -sfn "$decoy" "$FORGE_DIR/mock.sh"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  [[ "$output" == *"mock.sh"* ]]
  [[ "$output" == *"expected"* ]]
}

@test "REQ-635: --check fails when the whole forge projection is missing" {
  install_scratch
  rm -rf "$FORGE_DIR"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  [[ "$output" == *"port.sh is not a symlink"* ]]
}

# --- 2. declaration: the queue is not projected ------------------------------

@test "REQ-635: install.sh does NOT project the integration queue" {
  # The queue runs the mandatory gate OF THE REPOSITORY IT LANDS ON. A runtime
  # copy would be a hidden fork, silently gating another repo's default branch
  # with this repo's bar — so its absence here is the design, not an omission.
  install_scratch
  [ ! -e "$FORGE_DIR/queue.sh" ]
  [ ! -L "$FORGE_DIR/queue.sh" ]
  # and it is genuinely present in the source tree, so the assertion above is
  # about the projection rather than about a missing file
  [ -f "$SCRATCH_REPO/scripts/forge/queue.sh" ]
}

@test "REQ-635: --check rejects a queue.sh planted in the runtime forge directory" {
  install_scratch
  ln -sfn "$SCRATCH_REPO/scripts/forge/queue.sh" "$FORGE_DIR/queue.sh"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  [[ "$output" == *"integration queue must NOT be projected"* ]]
}

@test "REQ-635: --check rejects a stray adapter planted in the runtime forge directory" {
  # port.sh enumerates its selectable platforms by globbing this directory, so
  # any extra .sh dropped in becomes a sourceable FORGE_PLATFORM.
  install_scratch
  printf '#!/usr/bin/env bash\n: "not an adapter"\n' >"$FORGE_DIR/evil.sh"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  [[ "$output" == *"evil.sh"* ]]
  [[ "$output" == *"selectable platform"* ]]
}

# --- 1b. the runtime forge path itself, and apply-mode parity ----------------

@test "REQ-635: --check refuses a SYMLINKED ~/.claude/forge instead of resolving through it" {
  # A detector that follows the link certifies a directory it never inspected:
  # every check_link below resolves to the link's target, while port.sh — which
  # resolves its own location with `cd -P` — enumerates somewhere else and finds
  # no adapters at all. Refuse the shape rather than inspect the wrong place.
  install_scratch
  rm -rf "$FORGE_DIR"
  mkdir -p "$FAKE_HOME/elsewhere"
  ln -sfn "$FAKE_HOME/elsewhere" "$FORGE_DIR"

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  [[ "$output" == *"forge is a symlink"* ]]
  [[ "$output" == *"$FAKE_HOME/elsewhere"* ]]
}

@test "REQ-635: apply refuses a SYMLINKED ~/.claude/forge rather than projecting through it" {
  mkdir -p "$FAKE_HOME/.claude" "$FAKE_HOME/elsewhere"
  ln -sfn "$FAKE_HOME/elsewhere" "$FORGE_DIR"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -ne 0 ]
  [[ "$output" == *"forge is a symlink"* ]]
  # nothing was laundered into the link's target
  run ls "$FAKE_HOME/elsewhere"
  [ -z "$output" ]
}

@test "REQ-635: apply refuses a plain FILE where the forge directory belongs, with a diagnostic" {
  # Not cosmetic: `mkdir -p` over a plain file dies with a raw errno part-way
  # through the run, which reads as a broken installer rather than as a thing
  # the operator can fix.
  mkdir -p "$FAKE_HOME/.claude"
  printf 'not a directory\n' >"$FORGE_DIR"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -ne 0 ]
  [[ "$output" == *"exists and is not a directory"* ]]
  [[ "$output" != *"File exists"* ]]
}

@test "REQ-635: APPLY (not just --check) reports a planted queue.sh and a planted adapter" {
  # install.sh is what people run; --check is what they run once they already
  # suspect something. An apply that leaves a planted adapter sitting in the
  # runtime and exits 0 has reported a correct installation that is not one.
  install_scratch
  ln -sfn "$SCRATCH_REPO/scripts/forge/queue.sh" "$FORGE_DIR/queue.sh"

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -ne 0 ]
  [[ "$output" == *"integration queue must NOT be projected"* ]]
  # reported, never deleted — these are files in the user's home directory
  [ -e "$FORGE_DIR/queue.sh" ]

  rm "$FORGE_DIR/queue.sh"
  printf '#!/usr/bin/env bash\n: stray\n' >"$FORGE_DIR/evil.sh"
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -ne 0 ]
  [[ "$output" == *"evil.sh"* ]]
  [[ "$output" == *"selectable platform"* ]]
  [ -e "$FORGE_DIR/evil.sh" ]
}

@test "REQ-635: a DOT-NAMED stray is caught — the scan uses port.sh's own find, not a shell glob" {
  # `"$dir"/*` does not match a leading dot, so `.evil.sh` was invisible to the
  # scan while being perfectly visible — and sourceable — to port.sh, whose
  # `find -maxdepth 1 -name '*.sh'` does match it.
  install_scratch
  printf '#!/usr/bin/env bash\n: hidden\n' >"$FORGE_DIR/.evil.sh"

  # the dispatcher really would offer it (this is what makes the stray a finding)
  run bash -c "find '$FORGE_DIR' -maxdepth 1 -name '*.sh' -exec basename {} .sh \\;"
  [[ "$output" == *".evil"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  [[ "$output" == *".evil.sh"* ]]

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release "$REL"
  [ "$status" -ne 0 ]
  [[ "$output" == *".evil.sh"* ]]
}

@test "REQ-635: a SYMLINKED source file is refused, not dereferenced into the runtime" {
  # `[ -f ]` follows symlinks, so a committed scripts/forge/x.sh -> /outside
  # would be laundered into ~/.claude/forge as a legitimate-looking adapter that
  # port.sh will source.
  # AB#1037: a release holding such a link is refused at rollout, and the
  # release in effect (here: none yet) is not changed. A link OUT of the release
  # never reaches the forge rule: the export refuses every link that could
  # leave the release (SR-11), naming it ...
  ln -sfn /etc/hosts "$SCRATCH_REPO/scripts/forge/evilhost.sh"
  cut_release v9.9.10 scripts/forge/evilhost.sh

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release v9.9.10
  [ "$status" -ne 0 ]
  [[ "$output" == *"the link scripts/forge/evilhost.sh has an absolute target (/etc/hosts)"* ]]
  [ ! -e "$FORGE_DIR/evilhost.sh" ]
  [ ! -e "$STORE/current" ]

  # ... and one the export admits (it stays inside the release) is refused by
  # the forge rule itself: a forge source that is a symlink, named.
  ln -sfn port.sh "$SCRATCH_REPO/scripts/forge/evilhost.sh"
  cut_release v9.9.11 scripts/forge/evilhost.sh

  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp --release v9.9.11
  [ "$status" -ne 0 ]
  [[ "$output" == *"evilhost.sh is a symlink"* ]]
  [ ! -e "$FORGE_DIR/evilhost.sh" ]
  [ ! -e "$STORE/current" ]

  # ... and --check, judging the release in effect, reports a link planted in
  # it afterwards just the same. (The release's directories are sealed read-only,
  # AB#1037 SR-20: the plant needs its directory unsealed first.)
  install_scratch
  chmod u+w "$STORE/current/scripts/forge"
  ln -sfn /etc/hosts "$STORE/current/scripts/forge/evilhost.sh"
  run bash "$SCRATCH_REPO/scripts/install.sh" --check
  [ "$status" -ne 0 ]
  [[ "$output" == *"evilhost.sh is a symlink"* ]]
}

# --- 2b. declaration: onboard-project provisions and records the path --------

@test "REQ-635: onboard-project provisions forge.env from the shipped template" {
  local skill="$REPO_ROOT/$SKILL_REL"
  grep -qF 'forge.env' "$skill"
  grep -qF 'templates/forge.env.example' "$skill"
  [ -f "$REPO_ROOT/templates/forge.env.example" ]
  # the template it points at really carries the platform key the loader requires
  grep -qE '^FORGE_PLATFORM=' "$REPO_ROOT/templates/forge.env.example"
}

@test "REQ-635: onboard-project points at the PROJECTED port rather than a per-repo copy" {
  local skill="$REPO_ROOT/$SKILL_REL"
  grep -qF '~/.claude/forge/port.sh' "$skill"
  grep -qF 'scripts/install.sh --check' "$skill"
}

@test "REQ-635: onboard-project makes the landing route an explicit recorded decision" {
  local skill="$REPO_ROOT/$SKILL_REL"
  # BOTH outcomes are offered, including the "this repo does not publish" one —
  # an absent capability must be a decision, not a silent gap
  grep -qiE 'PR \+ required (CI|checks)' "$skill"
  grep -qiF 'does not publish from a drain' "$skill"
  # …and it is written down somewhere durable
  grep -qiF 'Delivery Path' "$skill"
  # …and the drain's response to an unrecorded path is a stop, not a substitute
  grep -qiF 'hands the step to the operator' "$skill"
}

@test "REQ-635: onboard-project forbids copying the integration queue into the target repo" {
  # Asserted against the UNWRAPPED text: the prose is hard-wrapped, so a
  # line-oriented grep for a sentence would be a line-break away from vacuous.
  local unwrapped
  unwrapped="$(tr '\n' ' ' <"$REPO_ROOT/$SKILL_REL")"

  run grep -qiE 'must \*{0,2}not\*{0,2} be +copied into the target repo' <<<"$unwrapped"
  [ "$status" -eq 0 ]

  # the reason, not just the rule — a rule shipped without its reason gets waived
  run grep -qiE 'runs the mandatory gate .?of the repositor' <<<"$unwrapped"
  [ "$status" -eq 0 ]
}

@test "REQ-635: onboarding does NOT offer queue adoption as a same-step choice" {
  # Review found the original step self-contradictory: it forbade copying
  # queue.sh in AND offered "queue adopted" as a choice in the same table, with
  # no mechanism by which a target repo could legitimately have one. The
  # resolution is that queue adoption is out of scope of onboarding and tracked
  # separately — assert the RESOLUTION, in all three files that carry it, so the
  # contradiction cannot quietly come back.
  local skill="$REPO_ROOT/$SKILL_REL"
  local readme="$REPO_ROOT/README.md"
  local tpl="$REPO_ROOT/templates/project-claude.md"
  local unwrapped
  unwrapped="$(tr '\n' ' ' <"$skill")"

  # the choice table offers two routes, and 'queue' is not a row in it
  run grep -qE '^\| \*\*queue\*\* \|' "$skill"
  [ "$status" -ne 0 ]

  # adoption is named as out of scope, and tracked
  run grep -qiE 'out of scope of onboarding' <<<"$unwrapped"
  [ "$status" -eq 0 ]
  grep -qF 'AB#666' "$skill"
  grep -qF '<!-- DEFERRED: AB#666 (queue adoption mechanism) -->' "$skill"

  # …and the same resolution reaches the two other surfaces an operator reads
  grep -qF 'AB#666' "$readme"
  grep -qF 'AB#666' "$tpl"
}

@test "REQ-635: the project CLAUDE.md template carries a Delivery Path slot to record it in" {
  local tpl="$REPO_ROOT/templates/project-claude.md"
  grep -qF '## Delivery Path' "$tpl"
  grep -qiF 'queue.sh' "$tpl"
  # the template's Landing line must not offer the queue as a value to write
  run grep -qE '^<!-- Landing:.*integration queue \(scripts/forge/queue\.sh' "$tpl"
  [ "$status" -ne 0 ]
}
