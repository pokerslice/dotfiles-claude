#!/usr/bin/env bats
# port.sh dual-mode dispatch — executing the port as a CLI must dispatch or fail
# loudly, never silently source-and-exit (exit 0, empty, no adapter call).
# Regression for the source-vs-exec footgun that caused a false-positive in
# board-setup verification. Hermetic: BOARD_DRY_RUN=1 forces dry-run.
REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  cd "$REPO_ROOT" || exit 1
  BOARD_CFG="$(mktemp "${TMPDIR:-/tmp}/port-cli-board-cfg.XXXXXX")"
  cat >"$BOARD_CFG" <<EOF
BOARD_PLATFORM=github
GITHUB_OWNER=pokerslice
GITHUB_REPO=turrar
GITHUB_PROJECT_ID=PVT_dummy
EOF
}

teardown() {
  rm -f "${BOARD_CFG:-}"
}

@test "port.sh executed with a valid command dispatches to the adapter (not a silent no-op)" {
  run env BOARD_CONFIG="$BOARD_CFG" BOARD_DRY_RUN=1 bash scripts/boards/port.sh query_ready
  [ "$status" -eq 0 ]
  # Proof it actually reached the adapter rather than source-and-exiting.
  grep -qiE 'DRY-RUN.*query ready' <<<"$output"
}

@test "port.sh executed with no command fails loudly (EX_USAGE), never exit-0-empty" {
  run env BOARD_CONFIG="$BOARD_CFG" BOARD_DRY_RUN=1 bash scripts/boards/port.sh
  [ "$status" -eq 64 ]
  grep -qi 'usage:' <<<"$output"
}

@test "port.sh executed with an unknown command fails loudly" {
  run env BOARD_CONFIG="$BOARD_CFG" BOARD_DRY_RUN=1 bash scripts/boards/port.sh bogus_cmd
  [ "$status" -eq 64 ]
  grep -qi 'usage:' <<<"$output"
}

@test "port.sh sourced still exposes functions without dispatching (source path intact)" {
  run env BOARD_CONFIG="$BOARD_CFG" BOARD_DRY_RUN=1 bash -c \
    'source scripts/boards/port.sh; declare -F query_ready >/dev/null && echo SOURCED_OK'
  [ "$status" -eq 0 ]
  grep -q 'SOURCED_OK' <<<"$output"
}
