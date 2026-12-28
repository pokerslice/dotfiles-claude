#!/usr/bin/env bats
# AB#918 — the link types docs/board-port.md declares, and what every adapter's
# link_items does with each of them.
#
# The contract declared Child and Satisfies while the azuredevops adapter mapped
# only Parent and Related, and nothing compared the two. Here the types come
# from the contract's own table (contract:link-types) and the adapters from
# their @port-adapter marker; this file lists neither. For every pair, the type
# must create exactly that link, or, where the table says the platform does not
# support it, be reported UNSUPPORTED with nothing written.
#
# Whether a link was created is OBSERVED, never taken from the adapter's exit
# code: on mock it is read back from the board's state, on the live adapters it
# is read from the requests a stub recorded. So the check also rejects an
# adapter that lies, which the fixture tests below show.
#
# Hermetic: curl, az and gh are PATH stubs, every port call runs under `env -i`,
# and the coordinates are placeholders. No live board.

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
BOARDS="${REPO_ROOT}/scripts/boards"

setup() {
  cd "$REPO_ROOT" || exit 1
  unset BOARD_CONTRACT_DOC
  # shellcheck source=/dev/null
  source "${BOARDS}/contract.sh"
  STUBDIR="${BATS_TEST_TMPDIR}/stubs"
  mkdir -p "$STUBDIR"
  links_write_stubs
}

# --- request-recording stubs --------------------------------------------------

# Each stub appends one line per call to $STUB_LOG. curl logs
# "<METHOD> <URL> <BODY>" and answers a GET from $STUB_ITEM. gh logs its argv;
# issue #N has node id I_N and Project item id PVTI_N.
links_write_stubs() {
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
method=GET out=/dev/null data="" prev=""
for a in "$@"; do
  case "$prev" in -X) method="$a" ;; -o) out="$a" ;; -d) data="$a" ;; esac
  prev="$a"
done
printf '%s %s %s\n' "$method" "${*: -1}" "$data" >>"$STUB_LOG"
if [ "$method" = GET ]; then cat "$STUB_ITEM" >"$out"; else echo '{}' >"$out"; fi
printf '200'
SH
  printf '#!/bin/bash\nexit 1\n' >"$STUBDIR/az"
  cat >"$STUBDIR/gh" <<'SH'
#!/bin/bash
printf '%s' "$*" | tr '\n' ' ' >>"$STUB_LOG"; echo >>"$STUB_LOG"
n=""
for a in "$@"; do case "$a" in n=*) n="${a#n=}" ;; esac; done
case "$1 $2" in
  "auth status"|"issue comment") exit 0 ;;
  "api graphql")
    case "$*" in
      *mutation*) echo '{"data":{}}' ;;
      *) printf '{"data":{"repository":{"issue":{"id":"I_%s","projectItems":{"nodes":[{"id":"PVTI_%s","project":{"id":"PVT_links"},"fieldValueByName":null}]}}}}}\n' "$n" "$n" ;;
    esac ;;
  *) echo "unexpected gh call: $*" >&2; exit 1 ;;
esac
SH
  chmod +x "$STUBDIR/curl" "$STUBDIR/az" "$STUBDIR/gh"
}

# links_case <boards-dir> <platform> — a fresh board for one call: its own
# state, log and board.env, the last built from the contract's configuration
# table (port-conformance.bats does the same).
links_case() {
  local key
  CASE_BOARDS="$1" CASE_PLATFORM="$2"
  CASE_DIR="$(mktemp -d "${BATS_TEST_TMPDIR}/case.XXXXXX")"
  : >"$CASE_DIR/log"
  echo '{"id":7,"rev":1,"relations":[]}' >"$CASE_DIR/item.json"
  {
    echo "BOARD_PLATFORM=$CASE_PLATFORM"
    for key in $(board_contract_config_keys "$CASE_PLATFORM" required 2>/dev/null); do
      case "$key" in
        GITHUB_PROJECT_ID) echo "$key=PVT_links" ;;
        *_ID) echo "$key=1" ;;
        *) echo "$key=conformance-placeholder" ;;
      esac
    done
  } >"$CASE_DIR/board.env"
}

# links_port [VAR=value ...] <op> [args...] — call the port on the current case.
# Leaves the exit code in $rc, the streams in $CASE_DIR/out and $CASE_DIR/err.
# A credential is present unless the caller overrides it.
links_port() {
  local -a vars=()
  while [[ "${1-}" == [A-Z]*=* ]]; do vars+=("$1"); shift; done
  rc=0
  env -i PATH="$STUBDIR:$PATH" HOME="$CASE_DIR" TMPDIR="$CASE_DIR" RUNNER_ID=links-test \
    BOARD_CONFIG="$CASE_DIR/board.env" MOCK_BOARD_STATE="$CASE_DIR/mock.json" \
    STUB_LOG="$CASE_DIR/log" STUB_ITEM="$CASE_DIR/item.json" \
    AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy GH_FIELD_SATISFIES_ID=PVTF_satisfies \
    ${vars[@]+"${vars[@]}"} \
    bash "$CASE_BOARDS/port.sh" "$@" >"$CASE_DIR/out" 2>"$CASE_DIR/err" || rc=$?
}

# --- what was written ----------------------------------------------------------

# One link has one spelling here: "<Type> <from> <to>", with Child(a,b) written
# as Parent(b,a), because the contract says they are the same link. A type that
# is another one with the ends swapped gets its line here.
links_canonical() {
  case "$1" in
    Child) echo "Parent $3 $2" ;;
    *) echo "$1 $2 $3" ;;
  esac
}

# links_observe_<platform> — every write the current case saw, one per line:
# a link under its canonical spelling, anything else as "other: ...". An adapter
# with no observer fails the check, so a new platform cannot pass unobserved.
links_observe_mock() {
  local ty from to
  [ -f "$CASE_DIR/mock.json" ] || return 0
  while read -r ty from to; do
    [ -z "$ty" ] || links_canonical "$ty" "$from" "$to"
  done < <(jq -r '.relations[]? | "\(.type) \(.from) \(.to)"' "$CASE_DIR/mock.json")
}

links_observe_azuredevops() {
  local method url body from rel to
  while read -r method url body; do
    [ "$method" != GET ] || continue
    from="${url##*/workitems/}"; from="${from%%\?*}"
    if [ "$method" != PATCH ] || ! jq -e 'length == 1 and .[0].op == "add" and .[0].path == "/relations/-"' <<<"$body" >/dev/null 2>&1; then
      echo "other: $method $url $body"; continue
    fi
    rel="$(jq -r '.[0].value.rel' <<<"$body")"
    to="$(jq -r '.[0].value.url | split("/")[-1]' <<<"$body")"
    case "$rel" in
      System.LinkTypes.Hierarchy-Forward) links_canonical Parent "$from" "$to" ;;
      System.LinkTypes.Hierarchy-Reverse) links_canonical Child "$from" "$to" ;;
      System.LinkTypes.Related)           links_canonical Related "$from" "$to" ;;
      *) echo "other: relation $rel $from $to" ;;
    esac
  done <"$CASE_DIR/log"
}

links_observe_github() {
  local line
  local sub='-f p=I_([0-9]+) -f c=I_([0-9]+)$' sat='-f i=PVTI_([0-9]+) -f f=PVTF_satisfies -f v=#([0-9]+)$'
  local cmt='^issue comment ([0-9]+) .*--body Related to #([0-9]+)$'
  while IFS= read -r line; do
    case "$line" in
      "auth status"*) ;;
      *addSubIssue*)
        if [[ "$line" =~ $sub ]]; then links_canonical Parent "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; else echo "other: $line"; fi ;;
      *updateProjectV2ItemFieldValue*)
        if [[ "$line" =~ $sat ]]; then links_canonical Satisfies "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; else echo "other: $line"; fi ;;
      "issue comment"*)
        if [[ "$line" =~ $cmt ]]; then links_canonical Related "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"; else echo "other: $line"; fi ;;
      "api graphql"*mutation*) echo "other: $line" ;;
      "api graphql"*) ;;
      *) echo "other: $line" ;;
    esac
  done <"$CASE_DIR/log"
}

# --- the check -----------------------------------------------------------------

# links_types — the declared types, one per line. Zero, or a cell that is not
# one word, is an error: an empty list would make every loop below pass.
links_types() {
  local types
  types="$(_board_contract_table link-types | _board_contract_cell 1)" || return 1
  if [ -z "$types" ] || grep -qvE '^[A-Za-z]+$' <<<"$types"; then
    echo "no link types, or a malformed one, parsed from $BOARD_CONTRACT_DOC: '$types'"
    return 1
  fi
  printf '%s\n' "$types"
}

# links_unsupported_on <type> — the platforms the contract lists for it.
links_unsupported_on() {
  local cell
  cell="$(_board_contract_table link-types | awk -F'|' -v t="$1" '
    { n = $2; gsub(/[` \t]/, "", n); if (n == t) { print; exit } }' | _board_contract_cell 3)"
  case "$cell" in
    '(none)') ;;
    '') echo "link type $1 has an empty 'UNSUPPORTED on' cell" >&2; return 1 ;;
    *) tr -d ' ' <<<"$cell" | tr ',' '\n' ;;
  esac
}

# links_verdict <boards-dir> <platform> <type> — THE rule. The real adapters and
# the lying fixtures are judged by it alone. 0 conformant; 1 with the reason.
links_verdict() {
  local boards="$1" platform="$2" type="$3" from=7 to=9 unsupported observed expected rc=0
  local at="$platform link_items $type"
  declare -F "links_observe_$platform" >/dev/null \
    || { echo "$at: this suite cannot observe what $platform writes; add links_observe_$platform"; return 1; }
  unsupported="$(links_unsupported_on "$type")" || return 1
  links_case "$boards" "$platform"
  if [ "$platform" = mock ]; then
    links_port create_item "Agent Enabled User Story" from; from="$(cat "$CASE_DIR/out")"
    links_port create_item "Agent Enabled User Story" to; to="$(cat "$CASE_DIR/out")"
  fi
  links_port link_items "$from" "$to" "$type"
  observed="$("links_observe_$platform")"

  if grep -qxF "$platform" <<<"$unsupported"; then
    [ "$rc" -eq 2 ] && grep -q '^ *UNSUPPORTED: ' "$CASE_DIR/err" \
      || { echo "$at: the contract says UNSUPPORTED; exited $rc: $(cat "$CASE_DIR/err")"; return 1; }
    [ -z "$observed" ] || { echo "$at: reported UNSUPPORTED but wrote '$observed'"; return 1; }
    return 0
  fi
  [ "$rc" -eq 0 ] || { echo "$at: exited $rc: $(cat "$CASE_DIR/err")"; return 1; }
  expected="$(links_canonical "$type" "$from" "$to")"
  [ "$observed" = "$expected" ] \
    || { echo "$at: exited 0, but the board got '$observed', not '$expected'"; return 1; }
}

# links_check_all <boards-dir> — every declared type on every discovered
# adapter. Reports every violation, not only the first, and the pairs checked.
links_check_all() {
  local boards="$1" types adapters adapter platform type n=0 bad=0
  types="$(links_types)" || { echo "$types"; return 1; }
  adapters="$(board_adapter_files "$boards")" || return 1
  # A platform the contract configures but discovery misses (a lost marker)
  # would otherwise just not be checked.
  for platform in $(board_contract_platforms); do
    grep -qE "/${platform}\.sh$" <<<"$adapters" || { echo "$platform is in the contract but was not discovered as an adapter"; bad=1; }
  done
  # A misspelt platform in the last column would never match an adapter.
  for type in $types; do
    for platform in $(links_unsupported_on "$type"); do
      grep -qE "/${platform}\.sh$" <<<"$adapters" || { echo "$type is UNSUPPORTED on '$platform', which is no adapter"; bad=1; }
    done
  done
  while IFS= read -r adapter; do
    platform="$(basename "$adapter" .sh)"
    for type in $types; do
      n=$((n + 1))
      links_verdict "$boards" "$platform" "$type" || bad=1
    done
  done <<<"$adapters"
  echo "checked $n pairs"
  [ "$n" -gt 0 ] && [ "$bad" -eq 0 ]
}

# links_fixture_boards <platform> — a copy of scripts/boards whose <platform>
# adapter also runs the code on stdin, with its own link_items renamed to
# honest_link_items. Prints the directory.
links_fixture_boards() {
  local dst; dst="$(mktemp -d "${BATS_TEST_TMPDIR}/boards.XXXXXX")"
  cp "${BOARDS}"/*.sh "${BOARDS}"/*.json "$dst/"
  {
    # shellcheck disable=SC2016  # code for the fixture, expanded when it is sourced
    echo 'eval "$(declare -f _adapter_link_items | sed "1s/_adapter_link_items/honest_link_items/")"'
    cat
  } >>"$dst/$1.sh"
  printf '%s\n' "$dst"
}

# links_rejects <boards-dir> <platform> <type> <reason> — the rule refuses this
# adapter, and for the reason the fixture was built to give.
links_rejects() {
  run links_verdict "$1" "$2" "$3"
  [ "$status" -eq 1 ] && [[ "$output" == *"$4"* ]] \
    || { echo "expected $2/$3 to be rejected with '$4'; got $status: $output"; return 1; }
}

# --- tests ----------------------------------------------------------------------

@test "AB#918: every declared link type creates that link or is reported UNSUPPORTED, on every adapter" {
  run links_check_all "$BOARDS"
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
}

@test "AB#918: the link type check fails when the contract yields no types or no adapter is found" {
  local doc="${BATS_TEST_TMPDIR}/contract.md" empty="${BATS_TEST_TMPDIR}/no-adapters"
  # The real table is there to begin with, so removing it is what fails below.
  run links_types
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }

  grep -v 'contract:link-types:' docs/board-port.md >"$doc"
  BOARD_CONTRACT_DOC="$doc" run links_check_all "$BOARDS"
  [ "$status" -ne 0 ] && [[ "$output" == *"no link types"* ]] || { echo "no anchors: $status $output"; return 1; }

  # Anchors and header, no rows.
  awk '/contract:link-types:begin/ { t = 1 } /contract:link-types:end/ { t = 0 }
       t && /^\| `/ { next } { print }' docs/board-port.md >"$doc"
  BOARD_CONTRACT_DOC="$doc" run links_check_all "$BOARDS"
  [ "$status" -ne 0 ] && [[ "$output" == *"no link types"* ]] || { echo "no rows: $status $output"; return 1; }

  mkdir -p "$empty"; cp "${BOARDS}/port.sh" "$empty/"
  run links_check_all "$empty"
  [ "$status" -ne 0 ] && [[ "$output" == *"no adapters found"* ]] || { echo "no adapters: $status $output"; return 1; }
}

@test "AB#918: an adapter that lies about a link type is rejected" {
  local dst
  # Success with nothing written, on a live adapter and on the reference one.
  dst="$(links_fixture_boards azuredevops <<<'_adapter_link_items() { return 0; }')"
  links_rejects "$dst" azuredevops Child "the board got ''"
  dst="$(links_fixture_boards mock <<<'_adapter_link_items() { return 0; }')"
  links_rejects "$dst" mock Satisfies "the board got ''"

  # Another link written in place of the one asked for, reported as done.
  dst="$(links_fixture_boards azuredevops <<<'_adapter_link_items() { honest_link_items "$1" "$2" "${3/Satisfies/Related}"; }')"
  links_rejects "$dst" azuredevops Satisfies "the contract says UNSUPPORTED; exited 0"
  run links_verdict "$dst" azuredevops Child     # the types it does not lie about still pass
  [ "$status" -eq 0 ] || { echo "$output"; return 1; }
  dst="$(links_fixture_boards mock <<<'_adapter_link_items() { honest_link_items "$1" "$2" "${3/Satisfies/Related}"; }')"
  links_rejects "$dst" mock Satisfies "the board got 'Related"

  # The right type with the ends the wrong way round.
  dst="$(links_fixture_boards azuredevops <<<'_adapter_link_items() { honest_link_items "$1" "$2" "${3/Child/Parent}"; }')"
  links_rejects "$dst" azuredevops Child "the board got 'Parent 7 9'"

  # UNSUPPORTED said while a link is written.
  dst="$(links_fixture_boards azuredevops <<'SH'
_adapter_link_items() {
  honest_link_items "$1" "$2" Related
  echo "  UNSUPPORTED: no such type" >&2; return 2
}
SH
)"
  links_rejects "$dst" azuredevops Satisfies "reported UNSUPPORTED but wrote 'Related 7 9'"

  # A declared type called unknown (what AB#918 found), and UNSUPPORTED claimed
  # for a type the contract does not list as unsupported there.
  dst="$(links_fixture_boards azuredevops <<<'_adapter_link_items() { echo "Error: Unsupported link type: \"$3\"" >&2; return 2; }')"
  links_rejects "$dst" azuredevops Child "exited 2"
  links_rejects "$dst" azuredevops Satisfies "the contract says UNSUPPORTED; exited 2"
  dst="$(links_fixture_boards mock <<<'_adapter_link_items() { echo "  UNSUPPORTED: no" >&2; return 2; }')"
  links_rejects "$dst" mock Child "exited 2"

  # A new adapter is discovered by its marker, and is not passed unobserved.
  dst="$(links_fixture_boards mock </dev/null)"
  printf '# @port-adapter: latecomer\n_adapter_link_items() { return 0; }\n' >"$dst/latecomer.sh"
  run links_check_all "$dst"
  [ "$status" -ne 0 ] && [[ "$output" == *"cannot observe what latecomer writes"* ]] || { echo "$status $output"; return 1; }
}

@test "AB#918: azuredevops Child keeps the pre-read, the id checks and the DRY-RUN path of link_items" {
  local rel
  # Already there, as Azure DevOps answers it on the child (URL case, project
  # GUID), whether it was made as Child(7,9) or as Parent(9,7): nothing written.
  links_case "$BOARDS" azuredevops
  echo '{"id":7,"rev":4,"relations":[{"rel":"System.LinkTypes.Hierarchy-Reverse","url":"https://dev.azure.com/o/0f1e-guid/_apis/wit/workItems/9"}]}' >"$CASE_DIR/item.json"
  links_port link_items 7 9 child
  [ "$rc" -eq 0 ] || { cat "$CASE_DIR/err"; return 1; }
  grep -q '^GET .*/workitems/7?' "$CASE_DIR/log"
  [ -z "$(links_observe_azuredevops)" ] || { cat "$CASE_DIR/log"; return 1; }

  # Another link between the two, or the same link to another item, is not it.
  for rel in Hierarchy-Forward:9 Related:9 Hierarchy-Reverse:19; do
    links_case "$BOARDS" azuredevops
    printf '{"id":7,"rev":4,"relations":[{"rel":"System.LinkTypes.%s","url":"https://dev.azure.com/o/p/_apis/wit/workItems/%s"}]}' \
      "${rel%:*}" "${rel#*:}" >"$CASE_DIR/item.json"
    links_port link_items 7 9 Child
    [ "$rc" -eq 0 ] && [ "$(links_observe_azuredevops)" = "Parent 9 7" ] \
      || { echo "with $rel present: exited $rc, wrote '$(links_observe_azuredevops)'"; return 1; }
  done

  links_case "$BOARDS" azuredevops
  links_port link_items 7 ../9 Child; [ "$rc" -eq 2 ]
  links_port link_items 7x 9 Child;   [ "$rc" -eq 2 ]
  links_port AZURE_DEVOPS_EXT_PAT= link_items 7 9 Child
  [ "$rc" -eq 0 ] || { cat "$CASE_DIR/err"; return 1; }
  grep -qF '[DRY-RUN] Would link work items' "$CASE_DIR/out"
  grep -qF 'Child (System.LinkTypes.Hierarchy-Reverse)' "$CASE_DIR/out"
  [ ! -s "$CASE_DIR/log" ] || { echo "a request was made: $(cat "$CASE_DIR/log")"; return 1; }
}

@test "AB#918: azuredevops Satisfies is UNSUPPORTED before any request and in DRY-RUN, and names the Related convention" {
  local pat
  for pat in dummy ''; do
    links_case "$BOARDS" azuredevops
    links_port AZURE_DEVOPS_EXT_PAT="$pat" link_items 7 9 satisfies
    [ "$rc" -eq 2 ] || { echo "exited $rc"; return 1; }
    grep -q '^ *UNSUPPORTED: .*Related' "$CASE_DIR/err" || { cat "$CASE_DIR/err"; return 1; }
    [ ! -s "$CASE_DIR/out" ] || { cat "$CASE_DIR/out"; return 1; }
    [ ! -s "$CASE_DIR/log" ] || { cat "$CASE_DIR/log"; return 1; }
  done
}

@test "AB#918: /refine's link_items line offers only declared types that every adapter supports" {
  local line type types n=0
  types="$(links_types)"
  line="$(grep -E '^link_items <from> <to> ' home/skills/refine/SKILL.md)"
  line="${line#link_items <from> <to> }"; line="${line%% *}"
  for type in ${line//|/ }; do
    n=$((n + 1))
    grep -qxF "$type" <<<"$types" || { echo "/refine offers '$type', which the contract does not declare"; return 1; }
    [ -z "$(links_unsupported_on "$type")" ] \
      || { echo "/refine offers '$type', UNSUPPORTED on: $(links_unsupported_on "$type")"; return 1; }
  done
  [ "$n" -gt 0 ]
}
