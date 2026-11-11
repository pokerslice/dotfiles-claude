#!/usr/bin/env bats
# @verifies REQ-524
# REQ-524 — "Adapter authority is resolved at runtime from ambient identity,
#            never from stored credentials"
#
# The requirements-lane record for the adapter authority contract. The
# behavioural assertions (no-write mode, non-interactive safety, rejected
# identity) live in the adapter-conformance suite and are RUN from here rather
# than restated, so there is one statement of each rule.
#
# Adapters are enumerated dynamically from their @port-adapter declarations —
# a platform added later is covered by these tests without being listed here.
#
# `run --separate-stderr` (bats >= 1.5) is used below to keep the PAT-mode
# fallback NOTICE (AB#527) out of $output for assertions that read stdout.
bats_require_minimum_version 1.5.0

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."

setup() {
  cd "$REPO_ROOT" || exit 1
  export AZDO_DISABLE_AAD=1
  unset AZURE_DEVOPS_EXT_PAT
  # shellcheck source=/dev/null
  source scripts/boards/contract.sh
}

# DEFERRED: AB#970 — duplicate-helper
run_conformance() {
  run env BOARD_CONFORMANCE_ADAPTER=mock bats -f "$1" --tap tests/harness/port-conformance.bats
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  local plan count
  # No plan line falls through to the check below, which names it.
  plan="$(grep -m1 -oE '^1\.\.[0-9]+' <<<"$output" || true)"
  count="${plan#1..}"
  [ -n "$count" ] || { echo "the conformance filter '$1' printed no TAP plan — this assertion would pass vacuously"; return 1; }
  [ "$count" -gt 0 ] || { echo "the conformance filter '$1' selected no tests — this assertion would pass vacuously"; return 1; }
}

@test "REQ-524: committed configuration carries coordinates, never credentials" {
  local f n=0
  for f in board.env templates/board.env*.example; do
    [ -e "$f" ] || continue
    n=$((n + 1))
    run grep -nE '^[[:space:]]*[A-Z_]*(PAT|TOKEN|SECRET|PASSWORD|API_KEY)[A-Z_]*=' "$f"
    [ "$status" -ne 0 ] || { echo "$f names a credential variable: $output"; return 1; }
  done
  [ "$n" -ge 2 ]
  # And it says where authority comes from instead.
  grep -qi 'authority\|auth' templates/board.env.example templates/board.env.github.example
}

@test "REQ-524: every adapter declares exactly one auth capability, from the fixed set" {
  local adapter cap n=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    cap="$(board_adapter_declaration "$adapter" auth-capability)"
    [ "$(grep -c . <<<"$cap")" -eq 1 ]
    case " $BOARD_AUTH_CAPABILITIES " in
      *" $cap "*) ;;
      *) echo "$adapter declares '$cap', not one of: $BOARD_AUTH_CAPABILITIES"; return 1 ;;
    esac
  done < <(board_adapter_files)
  [ "$n" -ge 3 ]
}

@test "REQ-524: an adapter that declares no auth capability is rejected" {
  local dst="${BATS_TEST_TMPDIR}/undeclared"
  mkdir -p "$dst"
  printf '#!/usr/bin/env bash\n# @port-adapter: silent\n' >"$dst/silent.sh"
  run board_adapter_declaration "$dst/silent.sh" auth-capability
  [ "$status" -ne 0 ]
}

@test "REQ-524: every adapter states the least authority its operations require" {
  local adapter least n=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    least="$(board_adapter_declaration "$adapter" auth-least-authority)"
    [ "${#least}" -ge 10 ] || { echo "$adapter states no least authority"; return 1; }
  done < <(board_adapter_files)
  # Discovery is by marker, so a stripped marker would empty this loop and pass
  # it. The floor is what turns that into a failure. Decommissioning an adapter
  # means lowering it deliberately.
  [ "$n" -ge 3 ]
}

@test "REQ-524: no adapter reads a credential it has not declared as its fallback" {
  local adapter declared hits v n=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    declared="$(board_adapter_declaration "$adapter" auth-fallback-var)"
    hits="$(grep -oE '\$\{?[A-Z][A-Z0-9_]*(PAT|TOKEN|SECRET|PASSWORD|KEY)[A-Z0-9_]*' "$adapter" \
      | sed 's/^\${\{0,1\}//' | LC_ALL=C sort -u || true)"
    for v in $hits; do
      [ "$v" = "$declared" ] \
        || { echo "$adapter reads \$$v but declares fallback '$declared'"; return 1; }
    done
  done < <(board_adapter_files)
  [ "$n" -ge 3 ]
}

@test "REQ-524: an adapter that can fall back to a credential declares a rotation obligation" {
  # Keyed on @auth-fallback-var, not @auth-capability. `azuredevops` declares
  # `federated` AND reads AZURE_DEVOPS_EXT_PAT: a capability-keyed rule exempts
  # the one adapter here that actually holds a rotatable secret, which is the
  # inversion this test exists to prevent.
  # Read the adapter's OWN row of the authority table. A whole-document grep
  # for the platform and "rotation" on one line is satisfied by an unrelated
  # row of the deviation register, and was.
  local adapter fallback row n=0 with_fallback=0
  while IFS= read -r adapter; do
    n=$((n + 1))
    fallback="$(board_adapter_declaration "$adapter" auth-fallback-var)"
    [ "$fallback" = "none" ] && continue
    with_fallback=$((with_fallback + 1))
    row="$(board_authority_row "$(basename "$adapter" .sh)")" \
      || { echo "$adapter has no row in the contract's authority table"; return 1; }
    grep -qi 'rotation' <<<"$row" \
      || { echo "$adapter falls back to \$$fallback, but its authority row states no rotation obligation"; return 1; }
  done < <(board_adapter_files)
  [ "$n" -ge 3 ]
  [ "$with_fallback" -ge 1 ]   # a live positive instance, not a dormant rule
  run_conformance 'credential fallback must carry a stated rotation obligation'
}

# -----------------------------------------------------------------------------
# Clause 4 (AB#527): a legacy credential is used only as an ANNOUNCED fallback.
# `_resolve_auth` used to select AZURE_DEVOPS_EXT_PAT silently; these are the
# behavioural, hermetic counterpart to the declaration-only checks above.
# -----------------------------------------------------------------------------

@test "REQ-524: a fallback credential run announces the fallback and its rotation obligation (PAT mode)" {
  # DEFERRED: AB#970 — leaked-tempdir
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-524-stubdir.XXXXXX")"
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id": 1}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
exit 1
SH
  chmod +x "$stubdir/az"

  PATH="$stubdir:$PATH" AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject \
    AZDO_COMPONENT=dummy AZDO_COMPONENT_ID=1 BOARD_PLATFORM=azuredevops \
    AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy \
    run --separate-stderr bash -c 'source scripts/boards/azuredevops.sh; _adapter_get_item 1'

  # The operation still succeeds under the fallback...
  [ "$status" -eq 0 ]
  [ "$output" = '{"id": 1}' ]
  # ...and the fallback and its rotation obligation are both stated, on stderr.
  grep -qi 'NOTICE' <<<"$stderr"
  grep -q 'AZURE_DEVOPS_EXT_PAT' <<<"$stderr"
  grep -qi 'rotation' <<<"$stderr"

  rm -rf "$stubdir"
}

@test "REQ-524: an ambient-identity run does not announce the legacy PAT fallback (AAD mode)" {
  # DEFERRED: AB#970 — leaked-tempdir
  local stubdir; stubdir="$(mktemp -d "${TMPDIR:-/tmp}/req-524-stubdir.XXXXXX")"
  # DEFERRED: AB#970 — unchecked-stub-input
  cat >"$stubdir/curl" <<'SH'
#!/bin/bash
out=""; prev=""
for a in "$@"; do [ "$prev" = "-o" ] && out="$a"; prev="$a"; done
[ -n "$out" ] && echo '{"id": 1}' > "$out"
printf '%s' "200"
SH
  chmod +x "$stubdir/curl"
  cat >"$stubdir/az" <<'SH'
#!/bin/bash
if [[ "$*" == *"get-access-token"* ]]; then
  echo "fake-aad-token"
  exit 0
fi
exit 1
SH
  chmod +x "$stubdir/az"

  # Ambient identity wins even though a (would-be) fallback credential is also
  # present: clause 3, and the negative half of clause 4's announcement.
  PATH="$stubdir:$PATH" AZDO_ORG=dummy-org AZDO_PROJECT=DummyProject \
    AZDO_COMPONENT=dummy AZDO_COMPONENT_ID=1 BOARD_PLATFORM=azuredevops \
    AZURE_DEVOPS_EXT_PAT=dummy-should-not-be-announced \
    run --separate-stderr bash -c 'unset AZDO_DISABLE_AAD; source scripts/boards/azuredevops.sh; _adapter_get_item 1'

  [ "$status" -eq 0 ]
  [ "$output" = '{"id": 1}' ]
  ! grep -qi 'NOTICE' <<<"$stderr" || false
  ! grep -q 'AZURE_DEVOPS_EXT_PAT' <<<"$stderr" || false

  rm -rf "$stubdir"
}

@test "REQ-524: with no identity the run completes, writes nothing, and says why" {
  run_conformance 'with no identity the run announces|absence of identity as the reason'
}

@test "REQ-524: resolution never prompts and never waits for input" {
  run_conformance 'never prompts and never waits'
}

@test "REQ-524: a rejected identity is a reported failure, not a silent no-write" {
  run_conformance 'rejected identity is a reported failure|identity the platform rejects fails loudly'
}

@test "REQ-524: the contract binds every adapter, including ones added later" {
  # Nothing enumerates adapters by name: discovery is by the @port-adapter
  # marker, so a new adapter is checked the moment it exists. Prove it by
  # adding one that violates the contract and watching the checks find it.
  local dst="${BATS_TEST_TMPDIR}/boards"
  mkdir -p "$dst"
  cp scripts/boards/*.sh scripts/boards/*.json "$dst/"
  cat >"$dst/latecomer.sh" <<'EOF'
#!/usr/bin/env bash
# @port-adapter: latecomer
# @port-contract: 1.0.0
# @auth-capability: borrowed-from-config
# @auth-least-authority: everything
# @auth-fallback-var: none
# @failure-vocabulary: strict
LATE_SECRET="${LATECOMER_API_TOKEN:-}"
EOF

  # It is discovered without being named anywhere...
  board_adapter_files "$dst" | grep -q 'latecomer.sh'

  # ...its capability is outside the enum...
  local cap; cap="$(board_adapter_declaration "$dst/latecomer.sh" auth-capability)"
  case " $BOARD_AUTH_CAPABILITIES " in
    *" $cap "*) echo "the fixture's bogus capability was accepted"; return 1 ;;
  esac

  # ...and it reads a credential it did not declare.
  local hits
  hits="$(grep -oE '\$\{?[A-Z][A-Z0-9_]*(PAT|TOKEN|SECRET|PASSWORD|KEY)[A-Z0-9_]*' "$dst/latecomer.sh" \
    | sed 's/^\${\{0,1\}//' | LC_ALL=C sort -u)"
  [ "$hits" = "LATECOMER_API_TOKEN" ]
  [ "$(board_adapter_declaration "$dst/latecomer.sh" auth-fallback-var)" != "$hits" ]
}
