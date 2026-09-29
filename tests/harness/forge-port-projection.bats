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
    "scripts/install.sh" "scripts/forge" "scripts/git-hooks/pre-commit" \
    ".gitleaks.toml" "templates" "$SKILL_REL"
  chmod +x "${BATS_FILE_TMPDIR}/template/scripts/git-hooks/pre-commit"
}

setup() {
  FAKE_HOME="$(mktemp -d)"
  export HOME="$FAKE_HOME"
  SCRATCH_PARENT="$(mktemp -d)"; SCRATCH_PARENT="$(cd -P "$SCRATCH_PARENT" && pwd)"
  SCRATCH_REPO="$SCRATCH_PARENT/repo"
  fixture_repo_copy "${BATS_FILE_TMPDIR}/template" "$SCRATCH_REPO"
  FORGE_DIR="$FAKE_HOME/.claude/forge"
}

teardown() {
  [ -n "${FAKE_HOME:-}" ] && rm -rf "$FAKE_HOME"
  [ -n "${SCRATCH_PARENT:-}" ] && rm -rf "$SCRATCH_PARENT"
  true
}

install_scratch() {
  run bash "$SCRATCH_REPO/scripts/install.sh" --no-mcp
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
    [ "$(readlink "$FORGE_DIR/$f")" = "$SCRATCH_REPO/scripts/forge/$f" ]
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
  run bash "$SCRATCH_REPO/scripts/install.sh" --dry-run --no-mcp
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
  # all three outcomes are offered, including the "this repo does not publish"
  # one — an absent capability must be a decision, not a silent gap
  grep -qiE 'PR \+ required (CI|checks)' "$skill"
  grep -qiF 'integration queue' "$skill"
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

@test "REQ-635: the project CLAUDE.md template carries a Delivery Path slot to record it in" {
  local tpl="$REPO_ROOT/templates/project-claude.md"
  grep -qF '## Delivery Path' "$tpl"
  grep -qiF 'queue.sh' "$tpl"
}
