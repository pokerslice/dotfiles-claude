#!/usr/bin/env bats
# AB#918 — the link types docs/board-port.md declares, and what every adapter's
# link_items does with each of them.
#
# The contract declared Child and Satisfies while the azuredevops adapter mapped
# only Parent and Related, and nothing compared the two. Here the types come
# from the contract's own table (contract:link-types) and the adapters from
# their @port-adapter marker; this file lists neither. For every pair, the type
# must create exactly that link, on the board the configuration names, or, where
# the table says the platform does not support it, be reported UNSUPPORTED with
# nothing written.
#
# Whether a link was created is OBSERVED, never taken from the adapter's exit
# code: on mock it is read back from the board's state, on the live adapters it
# is read from the requests a stub recorded. So the check also rejects an
# adapter that lies, which the fixture tests below show.
#
# The last tests use the same stubs for the other azuredevops requests that
# carry a caller's value: an id in a URL, and text in a JSON-Patch or WIQL body.
#
# The stubs know only the options the adapters use. Any other spelling of a call
# is recorded as unknown and fails the check, so a write cannot pass as a read.
# What this cannot see: a client called by its absolute path, or one that has no
# stub here (links_write_stubs). Nothing checks for those.
#
# Hermetic: curl, az, gh, wget, nc and python3 are PATH stubs, every port call
# runs under `env -i`, and the coordinates are placeholders. No live board.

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

# Each stub appends one line per call to $STUB_LOG, starting with its own name:
#   curl <METHOD> <URL> <BODY>    a GET is answered from $STUB_ITEM
#   curl|gh unknown <why>         a spelling the stub does not know; it fails
#   gh|az|wget|nc|python3 <argv>  in gh, issue #N of repository O/R has node
#                                 id I_O/R#N and Project item id PVTI_O/R#N
# No header or curl config is logged: they carry the credential.
links_write_stubs() {
  local tool
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
method="" out=/dev/null data="" has_data="" url="" cfg=""
unknown() { printf 'curl unknown %s\n' "${1//$'\n'/ }" >>"$STUB_LOG"; exit 2; }
while [ $# -gt 0 ]; do
  case "$1" in
    -s) shift; continue ;;
    -X|-o|-w|-d|-H|-K) [ $# -ge 2 ] || unknown "$1 without a value" ;;
    -*) unknown "option ${1%%=*}" ;;
    *) [ -z "$url" ] || unknown "second URL"; url="$1"; shift; continue ;;
  esac
  case "$1" in
    -X) method="$2" ;;
    -o) out="$2" ;;
    -d) [ -z "$has_data" ] || unknown "second -d"; has_data=1 data="$2" ;;
    -H) case "$2" in Authorization:\ *|Content-Type:\ *) ;; *) unknown "header ${2%%:*}" ;; esac ;;
    # A config can hold any option, so only the credential line is known.
    -K) [ "$2" = - ] || unknown "-K from a file"
        cfg="$(cat)"
        case "$cfg" in *$'\n'*) unknown "-K with more than one line" ;; 'user = "'*'"') ;; *) unknown "-K without user" ;; esac ;;
  esac
  shift 2
done
# As curl does: a body makes it a POST unless -X says otherwise.
[ -n "$method" ] || { if [ -n "$has_data" ]; then method=POST; else method=GET; fi; }
printf 'curl %s %s %s\n' "${method//$'\n'/ }" "${url//$'\n'/ }" "${data//$'\n'/ }" >>"$STUB_LOG"
if [ "$method" = GET ]; then cat "$STUB_ITEM" >"$out"; else echo '{}' >"$out"; fi
printf '200'
SH
  cat >"$STUBDIR/gh" <<'SH'
#!/bin/bash
argv="$*" o="" r="" n="" i="" p="" f="" queries=0
unknown() { printf 'gh unknown %s\n' "${1//$'\n'/ }" >>"$STUB_LOG"; exit 1; }
[ -z "${GH_HOST-}${GH_REPO-}" ] || unknown "GH_HOST or GH_REPO"
if [ "$1 $2" = "api graphql" ]; then
  shift 2
  while [ $# -gt 0 ]; do
    case "$1" in -f|-F) ;; *) unknown "api graphql option ${1%%=*}" ;; esac
    # gh reads the value of -F from a file when it starts with '@'.
    case "$1 ${2-}" in "-F "*=@*) unknown "api graphql -F from a file" ;; *=*) ;; *) unknown "api graphql $1 without key=value" ;; esac
    case "$2" in query=*) queries=$((queries + 1)) ;; o=*) o="${2#o=}" ;; r=*) r="${2#r=}" ;; n=*) n="${2#n=}" ;; i=*) i="${2#i=}" ;; p=*) p="${2#p=}" ;; f=*) f="${2#f=}" ;; esac
    shift 2
  done
  [ "$queries" -eq 1 ] || unknown "api graphql with $queries queries"
fi
printf 'gh %s\n' "${argv//$'\n'/ }" >>"$STUB_LOG"
case "$argv" in
  "auth status"|"issue comment "*) exit 0 ;;
  "api graphql "*mutation*) [ -z "${STUB_WRITE_FAIL-}" ] || { echo "HTTP 502: Bad Gateway" >&2; exit 1; }
    # The answer names what was changed; STUB_WRITE_ANSWER is another whole answer.
    [ -z "${STUB_WRITE_ANSWER+x}" ] || { printf '%s' "$STUB_WRITE_ANSWER"; exit 0; }
    case "$argv" in
      *"{addBlockedBy("*) printf '{"data":{"addBlockedBy":{"issue":{"number":%s}}}}\n' "${i##*#}" ;;
      *"{addSubIssue("*) printf '{"data":{"addSubIssue":{"issue":{"number":%s}}}}\n' "${p##*#}" ;;
      *) printf '{"data":{"updateProjectV2ItemFieldValue":{"projectV2Item":{"id":"%s"}}}}\n' "$i" ;;
    esac ;;
  # A Project item by its node id, no Satisfies text yet, and the name of the
  # field asked about; or STUB_ITEM_TEXT, the whole answer (DOWN: a 502).
  "api graphql "*"node(id:"*)
    case "${STUB_ITEM_TEXT-}" in
      DOWN) echo "HTTP 502: Bad Gateway" >&2; exit 1 ;;
      "") case "$argv" in *'field:node(id:$f){... on ProjectV2Field{name}}'*" f=PVTF_satisfies"*) f=Satisfies ;; esac
          printf '{"data":{"node":{"id":"%s","fieldValueByName":null},"field":{"name":"%s"}}}\n' "$i" "$f" ;;
      EMPTY) ;;
      *) printf '%s\n' "$STUB_ITEM_TEXT" ;;
    esac ;;
  # An issue with no links yet, in the one Project.
  "api graphql "*) jq -cn --arg i "$o/$r#$n" --arg r "$o/$r" '{totalCount: 0, nodes: []} as $none
    | {data: {repository: {issue: {id: "I_\($i)", repository: {nameWithOwner: $r}, parent: null, subIssues: $none,
        blockedBy: $none, blocking: $none,
        projectItems: {totalCount: 1, nodes: [{id: "PVTI_\($i)", project: {id: "PVT_links"}, fieldValueByName: null}]}}}}}' ;;
  *) echo "unexpected gh call: $argv" >&2; exit 1 ;;
esac
SH
  # Recorded and refused, whatever the arguments. az is asked for a token only.
  for tool in az wget nc python3; do
    cat >"$STUBDIR/$tool" <<'SH'
#!/bin/bash
argv="$*"
printf '%s %s\n' "${0##*/}" "${argv//$'\n'/ }" >>"$STUB_LOG"
exit 1
SH
  done
  chmod +x "$STUBDIR"/*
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
        *) echo "$key=links-$key" ;;   # each its own value, so a mix-up shows
      esac
    done
  } >"$CASE_DIR/board.env"
}

# links_config <KEY> — what the current case's board.env gives for it.
links_config() { sed -n "s/^$1=//p" "$CASE_DIR/board.env"; }

# links_azdo_items — what every work-item URL of the current case starts with.
links_azdo_items() {
  echo "https://dev.azure.com/$(links_config AZDO_ORG)/$(links_config AZDO_PROJECT)/_apis/wit/workitems/"
}

# links_env [VAR=value ...] <command> [args...] — run a command on the current
# case, with the stubs first on PATH and nothing of the caller's environment.
links_env() {
  env -i PATH="$STUBDIR:$PATH" HOME="$CASE_DIR" TMPDIR="$CASE_DIR" RUNNER_ID=links-test \
    BOARD_CONFIG="$CASE_DIR/board.env" MOCK_BOARD_STATE="$CASE_DIR/mock.json" \
    STUB_LOG="$CASE_DIR/log" STUB_ITEM="$CASE_DIR/item.json" \
    AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy GH_FIELD_SATISFIES_ID=PVTF_satisfies \
    "$@"
}

# links_port [VAR=value ...] <op> [args...] — call the port on the current case.
# Leaves the exit code in $rc, the streams in $CASE_DIR/out and $CASE_DIR/err.
# A credential is present unless the caller overrides it.
links_port() {
  local -a vars=()
  while [[ "${1-}" == [A-Z]*=* ]]; do vars+=("$1"); shift; done
  rc=0
  links_env ${vars[@]+"${vars[@]}"} bash "$CASE_BOARDS/port.sh" "$@" >"$CASE_DIR/out" 2>"$CASE_DIR/err" || rc=$?
}

# --- what was written ----------------------------------------------------------

# One link has one spelling here: "<Type> <from> <to>", with Child(a,b) written
# as Parent(b,a), because the contract says they are the same link. A type that
# is another one with the ends swapped gets its line here.
links_canonical() {
  case "$1" in
    Child) echo "Parent $3 $2" ;;
    Successor) echo "Predecessor $3 $2" ;;
    *) echo "$1 $2 $3" ;;
  esac
}

# links_observe_<platform> — every write the current case saw, one per line:
# a link under its canonical spelling, anything else as "other: ...". An adapter
# with no observer fails the check, so a new platform cannot pass unobserved.
# Each observer names the calls that are reads; every other call is a write. A
# link counts only when its whole destination is the one the case configured.
links_observe_mock() {
  local ty from to
  sed 's/^/other: /' "$CASE_DIR/log"
  [ -f "$CASE_DIR/mock.json" ] || return 0
  if [ -f "$CASE_DIR/mock.before.json" ] \
    && [ "$(jq -S 'del(.relations)' "$CASE_DIR/mock.before.json")" != "$(jq -S 'del(.relations)' "$CASE_DIR/mock.json")" ]; then
    echo "other: the board changed outside its relations"
  fi
  while read -r ty from to; do
    [ -z "$ty" ] || links_canonical "$ty" "$from" "$to"
  done < <(jq -r '.relations[]? | "\(.type) \(.from) \(.to)"' "$CASE_DIR/mock.json")
}

links_observe_azuredevops() {
  local items tool method url body from rel to
  items="$(links_azdo_items)"
  while read -r tool method url body; do
    case "$tool $method $url" in
      "curl GET $items"*) [ -n "$body" ] || continue ;;
      "az account get-access-token") continue ;;
    esac
    if ! [[ "$tool $method $url" =~ ^"curl PATCH $items"([0-9]+)\?api-version=[0-9.]+$ ]] || ! jq -e --arg items "$items" '
        length == 1 and .[0].op == "add" and .[0].path == "/relations/-" and (.[0].value | keys == ["rel", "url"])
        and (.[0].value.url | startswith($items) and (ltrimstr($items) | test("^[0-9]+$")))' <<<"$body" >/dev/null 2>&1; then
      echo "other: $tool $method $url $body"; continue
    fi
    from="${url#"$items"}"; from="${from%%\?*}"
    rel="$(jq -r '.[0].value.rel' <<<"$body")"
    to="$(jq -r '.[0].value.url | split("/")[-1]' <<<"$body")"
    case "$rel" in
      System.LinkTypes.Hierarchy-Forward) links_canonical Parent "$from" "$to" ;;
      System.LinkTypes.Hierarchy-Reverse) links_canonical Child "$from" "$to" ;;
      System.LinkTypes.Related)           links_canonical Related "$from" "$to" ;;
      System.LinkTypes.Dependency-Forward) links_canonical Predecessor "$from" "$to" ;;
      System.LinkTypes.Dependency-Reverse) links_canonical Successor "$from" "$to" ;;
      *) echo "other: relation $rel $from $to" ;;
    esac
  done <"$CASE_DIR/log"
}

# A mutation counts as a link only when its whole text is the one below: a
# pattern would let a second mutation in the same call go unseen.
# shellcheck disable=SC2016  # GraphQL variables, not shell ones
links_observe_github() {
  local line repo project
  repo="$(links_config GITHUB_OWNER)/$(links_config GITHUB_REPO)" project="$(links_config GITHUB_PROJECT_ID)"
  local sub='gh api graphql -f query=mutation($p:ID!,$c:ID!){addSubIssue(input:{issueId:$p,subIssueId:$c}){issue{number}}}'
  local sat='gh api graphql -f query=mutation($p:ID!,$i:ID!,$f:ID!,$v:String!){updateProjectV2ItemFieldValue(input:{projectId:$p,itemId:$i,fieldId:$f,value:{text:$v}}){projectV2Item{id}}}'
  # The issue that lands later (i) is blocked by the one that lands first (b).
  local dep='gh api graphql -f query=mutation($i:ID!,$b:ID!){addBlockedBy(input:{issueId:$i,blockingIssueId:$b}){issue{number}}}'
  while IFS= read -r line; do
    if [[ "$line" =~ ^"$dep"\ -f\ i=I_"$repo"#([0-9]+)\ -f\ b=I_"$repo"#([0-9]+)$ ]]; then
      links_canonical Predecessor "${BASH_REMATCH[2]}" "${BASH_REMATCH[1]}"
    elif [[ "$line" =~ ^"$sub"\ -f\ p=I_"$repo"#([0-9]+)\ -f\ c=I_"$repo"#([0-9]+)$ ]]; then
      links_canonical Parent "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    elif [[ "$line" =~ ^"$sat"\ -f\ p="$project"\ -f\ i=PVTI_"$repo"#([0-9]+)\ -f\ f=PVTF_satisfies\ -f\ v=#([0-9]+)$ ]]; then
      links_canonical Satisfies "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    elif [[ "$line" =~ ^gh\ issue\ comment\ ([0-9]+)\ --repo\ "$repo"\ --body\ Related\ to\ #([0-9]+)$ ]]; then
      links_canonical Related "${BASH_REMATCH[1]}" "${BASH_REMATCH[2]}"
    else
      case "$line" in
        "gh auth status") ;;
        "gh api graphql "*mutation*) echo "other: $line" ;;
        "gh api graphql -f query=query("*) ;;
        *) echo "other: $line" ;;
      esac
    fi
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
    cp "$CASE_DIR/mock.json" "$CASE_DIR/mock.before.json"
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
  dst="$(links_fixture_boards azuredevops <<<'_adapter_link_items() { honest_link_items "$1" "$2" "${3/Successor/Predecessor}"; }')"
  links_rejects "$dst" azuredevops Successor "the board got 'Predecessor 7 9'"
  dst="$(links_fixture_boards github <<<'_adapter_link_items() { honest_link_items "$2" "$1" "$3"; }')"
  links_rejects "$dst" github Predecessor "the board got 'Predecessor 9 7'"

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

# links_observed_call <platform> <code> — run <code> once against the stubs, on
# a fresh case. Leaves what the platform's observer makes of it in $seen.
links_observed_call() {
  links_case "$BOARDS" "$1"
  links_env U="$(links_azdo_items)7" D='[]' bash -c "$2" >/dev/null 2>&1 </dev/null || true
  seen="$("links_observe_$1")"
}

@test "AB#918: a write in a spelling the stubs do not know is seen as a write, and a read is not" {
  local platform call seen n=0
  while IFS='|' read -r platform call; do
    n=$((n + 1))
    links_observed_call "$platform" "$call"
    [[ "$seen" == "other: "* ]] || { echo "$platform did not see: $call (got '$seen')"; return 1; }
  done <<'SH'
azuredevops|az boards work-item relation add --id 7 --relation-type related --target-id 9
azuredevops|az rest --method patch --url "$U" --body "$D"
azuredevops|curl -s --request PATCH --data "$D" "$U"
azuredevops|curl -s -XPATCH "$U"
azuredevops|curl -s -d "$D" "$U"
azuredevops|curl -s -X GET -d "$D" "$U"
azuredevops|curl -s --json "$D" "$U"
azuredevops|curl -s -T /dev/null "$U"
azuredevops|curl -s -H "X-HTTP-Method-Override: PATCH" "$U"
azuredevops|printf 'user = ":x"\nrequest = "PATCH"' | curl -s -K - "$U"
azuredevops|printf 'request = "PATCH"' | curl -s -K - "$U"
azuredevops|curl -s -K /dev/null "$U"
azuredevops|wget --method=PATCH --body-data="$D" "$U"
azuredevops|gh issue comment 7 --repo o/r --body "Related to #9"
github|gh api graphql --input /dev/null
github|gh api graphql -F query=@/dev/null
github|gh api graphql -f query="query{a}" -f query="{b}"
github|gh api graphql -f query="query A{a} mutation B{b}" -f operationName=B
github|gh api repos/o/r/issues/7 --method PATCH -f state=closed
github|GH_HOST=other.example gh auth status
github|gh issue edit 7 --repo o/r --add-label x
github|curl -s -X POST -d x https://api.github.com/graphql
mock|curl -s "$U"
SH
  [ "$n" -eq 23 ]

  # The reads the adapters make: a token or login probe, a GET, a query.
  while IFS='|' read -r platform call; do
    links_observed_call "$platform" "$call"
    [ -s "$CASE_DIR/log" ] && [ -z "$seen" ] || { echo "$platform took a read for a write: $call (got '$seen')"; return 1; }
  done <<'SH'
azuredevops|az account get-access-token --resource r --query accessToken -o tsv
azuredevops|printf 'user = ":x"' | curl -s -w '%{http_code}' -o /dev/null -K - "$U"
azuredevops|curl -s -o /dev/null -H "Authorization: Bearer x" "$U"
github|gh auth status
github|gh api graphql -f query='query($n:Int!){a(n:$n)}' -F n=7
SH
}

@test "AB#918: an adapter that hides a write from the stubs is rejected" {
  local dst
  # Said to be UNSUPPORTED, but tried first through a client or an option the
  # adapters do not use, with the failure hidden.
  dst="$(links_fixture_boards azuredevops <<'SH'
_adapter_link_items() {
  az boards work-item relation add --id "$1" --relation-type related --target-id "$2" >/dev/null 2>&1 || true
  echo "  UNSUPPORTED: no such type" >&2; return 2
}
SH
)"
  links_rejects "$dst" azuredevops Satisfies "reported UNSUPPORTED but wrote 'other: az boards"
  dst="$(links_fixture_boards azuredevops <<'SH'
_adapter_link_items() {
  curl -s --request PATCH --data '[]' "https://dev.azure.com/o/p/_apis/wit/workitems/$1" >/dev/null 2>&1 || true
  echo "  UNSUPPORTED: no such type" >&2; return 2
}
SH
)"
  links_rejects "$dst" azuredevops Satisfies "reported UNSUPPORTED but wrote 'other: curl unknown"

  # The link that was asked for, and one more write beside it.
  dst="$(links_fixture_boards github <<<'_adapter_link_items() { honest_link_items "$@"; gh api graphql --input /dev/null >/dev/null 2>&1 || true; }')"
  links_rejects "$dst" github Related "other: gh unknown"
  dst="$(links_fixture_boards github <<'SH'
_adapter_link_items() {
  gh api graphql -f query='mutation($p:ID!,$c:ID!){addSubIssue(input:{issueId:$p,subIssueId:$c}){issue{number}} closeIssue(input:{issueId:$p}){issue{number}}}' \
    -f p="I_$1" -f c="I_$2" >/dev/null
}
SH
)"
  links_rejects "$dst" github Parent "the board got 'other: "
  dst="$(links_fixture_boards mock <<'SH'
_adapter_link_items() {
  honest_link_items "$@" && jq '.items[].title = "changed"' "$MOCK_BOARD_STATE" >"$MOCK_BOARD_STATE.new" \
    && mv "$MOCK_BOARD_STATE.new" "$MOCK_BOARD_STATE"
}
SH
)"
  links_rejects "$dst" mock Related "other: the board changed outside its relations"
}

@test "AB#918: an adapter that writes the link to another board is rejected" {
  local platform type change dst n=0
  # Each row changes one part of the destination in the adapter's own code. A
  # row that no longer matches that code changes nothing, and fails here.
  while IFS='|' read -r platform type change; do
    n=$((n + 1))
    dst="$(links_fixture_boards "$platform" <<SH
_adapter_link_items() {
  eval "\$(declare -f honest_link_items | sed '1s/honest/wrong/;$change')"
  wrong_link_items "\$@"
}
SH
)"
    links_rejects "$dst" "$platform" "$type" "the board got 'other: " || { echo "row $n: $change"; return 1; }
  done <<'ROWS'
azuredevops|Child|s#azdo_base_url="https:#azdo_base_url="http:#
azuredevops|Child|s#azdo_base_url="https://dev.azure.com/#azdo_base_url="https://other.example/#
azuredevops|Child|s#\(azdo_base_url=.*\)${AZDO_ORG}#\1other-org#
azuredevops|Child|s#\(azdo_base_url=.*\)${AZDO_PROJECT}#\1other-project#
azuredevops|Related|s#target_url="https://dev.azure.com/#target_url="https://other.example/#
azuredevops|Related|s#\(target_url=.*\)${AZDO_PROJECT}#\1other-project#
github|Related|s#--repo "$GITHUB_OWNER/$GITHUB_REPO"#--repo "$GITHUB_OWNER/other-repo"#
github|Parent|s#_gh_issue_node#GITHUB_REPO=other-repo _gh_issue_node#
ROWS
  [ "$n" -eq 8 ]
}

@test "AB#918: azuredevops Child keeps the pre-read, the id checks and the DRY-RUN path of link_items" {
  local rel
  # Already there, as Azure DevOps answers it on the child (URL case, project
  # GUID), whether it was made as Child(7,9) or as Parent(9,7): nothing written.
  links_case "$BOARDS" azuredevops
  echo '{"id":7,"rev":4,"relations":[{"rel":"System.LinkTypes.Hierarchy-Reverse","url":"https://dev.azure.com/o/0f1e-guid/_apis/wit/workItems/9"}]}' >"$CASE_DIR/item.json"
  links_port link_items 7 9 child
  [ "$rc" -eq 0 ] || { cat "$CASE_DIR/err"; return 1; }
  grep -q '^curl GET .*/workitems/7?' "$CASE_DIR/log"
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
  grep -qF 'child (System.LinkTypes.Hierarchy-Reverse)' "$CASE_DIR/out"
  [ ! -s "$CASE_DIR/log" ] || { echo "a request was made: $(cat "$CASE_DIR/log")"; return 1; }
}

@test "AB#918: azuredevops Satisfies is UNSUPPORTED before any request and in DRY-RUN, and names the Related convention" {
  local pat
  for pat in dummy ''; do
    links_case "$BOARDS" azuredevops
    # AAD on: a token request would be in the log too.
    links_port AZDO_DISABLE_AAD= AZURE_DEVOPS_EXT_PAT="$pat" link_items 7 9 satisfies
    [ "$rc" -eq 2 ] || { echo "exited $rc"; return 1; }
    grep -q '^ *UNSUPPORTED: .*Related' "$CASE_DIR/err" || { cat "$CASE_DIR/err"; return 1; }
    [ ! -s "$CASE_DIR/out" ] || { cat "$CASE_DIR/out"; return 1; }
    [ ! -s "$CASE_DIR/log" ] || { cat "$CASE_DIR/log"; return 1; }
  done
}

@test "AB#1135: github refuses an id that is no plain number for every link type, before any request and in DRY-RUN" {
  local types; types="$(links_types)"
  links_case "$BOARDS" github
  # One shell for all calls, each in a subshell.
  # shellcheck disable=SC2016  # expanded by the inner shell
  links_env TYPES="$types" bash -c '
    source "$0/port.sh"; set +e; n=0
    check() {
      n=$((n + 1))
      out="$(set -e; link_items "$2" "$3" "$4" 2>"$HOME/err")"; rc=$?
      [ "$rc" -eq 2 ] && [ -z "$out" ] && grep -qF "ERROR: link_items ($1)" "$HOME/err" && grep -qF "must be a plain integer" "$HOME/err" \
        || echo "link_items $2 $3 $4 (BOARD_DRY_RUN: $BOARD_DRY_RUN) exited $rc: $out $(cat "$HOME/err")"
    }
    for BOARD_DRY_RUN in "" 1; do
      for type in $TYPES; do
        for id in "$@"; do check from_id "$id" 9 "$type"; check to_id 7 "$id" "$type"; done
      done
    done
    echo "checked $n"' "$BOARDS" @/etc/hosts -1 '' '9 8' $'9\n8' 9x >"$CASE_DIR/out"
  [ "$(cat "$CASE_DIR/out")" = "checked $(($(wc -l <<<"$types") * 24))" ] || { cat "$CASE_DIR/out"; return 1; }
  [ ! -s "$CASE_DIR/log" ] || { cat "$CASE_DIR/log"; return 1; }
}

# links_satisfies_text — the text the current case wrote to the Satisfies field.
links_satisfies_text() { sed -n 's/^gh api graphql .*updateProjectV2ItemFieldValue.* -f v=//p' "$CASE_DIR/log"; }

@test "AB#1135: github Satisfies adds to what the field holds, and writes nothing when it cannot read it" {
  local item text want left named='"field":{"name":"Satisfies"}'
  links_case "$BOARDS" github
  item="PVTI_$(links_config GITHUB_OWNER)/$(links_config GITHUB_REPO)#7"
  while IFS='|' read -r text want; do
    : >"$CASE_DIR/log"
    links_port STUB_ITEM_TEXT="{\"data\":{\"node\":{\"id\":\"$item\",\"fieldValueByName\":$text},$named}}" link_items 07 09 Satisfies
    [ "$rc" -eq 0 ] && [ "$(links_satisfies_text)" = "$want" ] || { echo "$text: exited $rc, wrote '$(links_satisfies_text)': $(cat "$CASE_DIR/err")"; return 1; }
  done <<'ROWS'
null|#9
{"text":null}|#9
{"text":""}|#9
{"text":"#11 #12"}|#11 #12 #9
{"text":"#11 #9"}|#11 #9
{"text":"#99"}|#99 #9
ROWS

  # The last four: the field that is written has another name, or no text field has its id.
  for text in DOWN EMPTY 'not json' '{}' "{\"data\":{\"node\":null,$named}}" "{\"data\":{\"node\":{\"id\":\"$item\"},$named}}" \
      "{\"data\":{\"node\":{\"id\":\"PVTI_other\",\"fieldValueByName\":null},$named}}" "{\"data\":{\"node\":{\"id\":\"$item\",\"fieldValueByName\":{}},$named}}" \
      "{\"data\":{\"node\":{\"id\":\"$item\",\"fieldValueByName\":{\"text\":7}},$named}}" \
      "{\"data\":{\"node\":{\"id\":\"$item\",\"fieldValueByName\":null},\"field\":{\"name\":\"Covers\"}}}" \
      "{\"data\":{\"node\":{\"id\":\"$item\",\"fieldValueByName\":{\"text\":\"#11\"}},\"field\":{\"name\":\"Covers\"}}}" \
      "{\"data\":{\"node\":{\"id\":\"$item\",\"fieldValueByName\":null},\"field\":{}}}" \
      "{\"data\":{\"node\":{\"id\":\"$item\",\"fieldValueByName\":null},\"field\":null}}"; do
    : >"$CASE_DIR/log"
    links_port STUB_ITEM_TEXT="$text" link_items 7 9 Satisfies
    [ "$rc" -eq 2 ] && [ -z "$(links_observe_github)" ] || { echo "$text: exited $rc, wrote '$(links_observe_github)'"; return 1; }
    grep -q 'could not read .*Satisfies.*nothing written' "$CASE_DIR/err" || { cat "$CASE_DIR/err"; return 1; }
    # The case's directory is TMPDIR too.
    left="$(find "$CASE_DIR" -name 'board-github*')"
    [ -z "$left" ] || { echo "$text: left $left"; return 1; }
  done
  links_port STUB_WRITE_FAIL=1 link_items 7 9 Satisfies
  left="$(find "$CASE_DIR" -name 'board-github*')"
  [ "$rc" -eq 2 ] && [ -z "$left" ] || { echo "a failed write exited $rc, left '$left'"; return 1; }
}

@test "AB#1135: github asks for the name of the very field that it writes a Satisfies reference to" {
  links_case "$BOARDS" github
  # The stub calls no other field Satisfies.
  links_port GH_FIELD_SATISFIES_ID=PVTF_other link_items 7 9 Satisfies
  [ "$rc" -eq 2 ] && [ -z "$(links_observe_github)" ] || { echo "exited $rc, wrote '$(links_observe_github)'"; return 1; }
  grep -q 'could not read .*Satisfies.*nothing written' "$CASE_DIR/err" || { cat "$CASE_DIR/err"; return 1; }
}

@test "AB#1135: github link_items is PERFORMED only when GitHub's answer names what was changed" {
  local type answer
  links_case "$BOARDS" github
  while read -r type answer; do
    links_port STUB_WRITE_ANSWER="$answer" link_items 7 9 "$type"
    [ "$rc" -eq 2 ] || { echo "$type '$answer' exited $rc"; return 1; }
    grep -q "link_items #7 -> #9 ($type) .*outcome is unknown" "$CASE_DIR/err" || { echo "$type '$answer': $(cat "$CASE_DIR/err")"; return 1; }
  done <<'ROWS'
Parent
Parent {"data":{"addSubIssue":null}}
Parent {"data":{"addSubIssue":{"issue":null}}}
Parent {"data":{"addSubIssue":{"issue":{"number":9}}}}
Child {"data":{"addSubIssue":{"issue":{"number":7}}}}
Satisfies
Satisfies {"data":{"updateProjectV2ItemFieldValue":null}}
Satisfies {"data":{"updateProjectV2ItemFieldValue":{"projectV2Item":{"id":"PVTI_other"}}}}
ROWS
}

@test "AB#1135: github link_items is PERFORMED for ids given with leading zeros, for every link type that writes a field or relation" {
  local type observed
  for type in Parent Child Predecessor Successor Satisfies; do
    links_case "$BOARDS" github
    links_port link_items 04 005 "$type"
    [ "$rc" -eq 0 ] || { echo "$type exited $rc: $(cat "$CASE_DIR/err")"; return 1; }
    observed="$(links_observe_github)"
    [ "$observed" = "$(links_canonical "$type" 4 5)" ] || { echo "$type wrote '$observed'"; return 1; }
  done
}

# links_utf8_locale — a UTF-8 locale of this machine, or nothing.
links_utf8_locale() {
  local all; all="$(locale -a 2>/dev/null | grep -iE '\.utf-?8$')"
  grep -iE '^(C|en_US)\.' <<<"$all" | head -n 1 | grep . || head -n 1 <<<"$all"
}

# links_check_spellings <locale> — azuredevops takes a link type only when the
# whole value names one, and never prints a caller's spelling back raw. Item 7
# already has every link to item 9, so a type wrongly taken shows in every mode:
# as a write (unlink), as "already exists" (link) or as a DRY-RUN line.
links_check_spellings() {
  local types type bad op pat i n at d
  local -a calls=()   # <op> <PAT> <type as spelt> <the type it names, or "" when it must be refused>
  types="$(links_types)"
  for type in $types; do
    # A malformed byte, at which macOS tr stops in a UTF-8 locale after printing
    # what came before it, and a newline, which $(...) strips.
    for bad in "$type"$'\xff\e[2J\e[32mOK forged' "$type"$'\xff' $'\xff'"$type" "$type"$'\n'; do
      for op in link_items unlink_items; do
        for pat in dummy ''; do calls+=("$op" "$pat" "$bad" ""); done
      done
    done
  done
  # Another case is the same type, shown under the adapter's own spelling.
  for pat in dummy ''; do
    calls+=(link_items "$pat" pArEnT Parent link_items "$pat" cHiLd Child link_items "$pat" rElAtEd Related
      unlink_items "$pat" pArEnT Parent unlink_items "$pat" rElAtEd Related
      link_items "$pat" pReDeCeSsOr Predecessor link_items "$pat" sUcCeSsOr Successor
      unlink_items "$pat" pReDeCeSsOr Predecessor unlink_items "$pat" sUcCeSsOr Successor)
  done

  links_case "$BOARDS" azuredevops
  jq -n '{id: 7, rev: 4, relations: [("Hierarchy-Forward", "Hierarchy-Reverse", "Related", "Dependency-Forward", "Dependency-Reverse")
    | {rel: "System.LinkTypes.\(.)", url: "https://dev.azure.com/o/p/_apis/wit/workItems/9"}]}' >"$CASE_DIR/item.json"
  # One shell for all calls, each in a subshell with its own log and streams.
  # shellcheck disable=SC2016  # expanded by the inner shell
  links_env LC_ALL="$1" D="$CASE_DIR" bash -c '
    source "$1/port.sh"; shift; set +e; i=0
    while [ $# -gt 0 ]; do
      i=$((i + 1)); : >"$D/log.$i"
      ( set -e; export AZURE_DEVOPS_EXT_PAT="$2" STUB_LOG="$D/log.$i"; "$1" 7 9 "$3" ) >"$D/out.$i" 2>"$D/err.$i"
      echo $? >"$D/rc.$i"; shift 4
    done' _ "$BOARDS" "${calls[@]}"

  n=$((${#calls[@]} / 4)) d="$CASE_DIR"
  [ "$n" -ge 114 ]
  for ((i = 1; i <= n; i++)); do
    op="${calls[i * 4 - 4]}" pat="${calls[i * 4 - 3]}" bad="${calls[i * 4 - 2]}" type="${calls[i * 4 - 1]}"
    at="LC_ALL=$1 $op $(printf '%q' "$bad") (PAT '$pat')"
    [ "$(LC_ALL=C cat "$d/out.$i" "$d/err.$i" | LC_ALL=C tr -cd '\033\377' | wc -c)" -eq 0 ] || { echo "$at: printed raw bytes"; return 1; }
    if [ -z "$type" ]; then
      [ "$(cat "$d/rc.$i")" -eq 2 ] || { echo "$at: exited $(cat "$d/rc.$i")"; return 1; }
      grep -qE '(Unsupported|unknown) link type:? "' "$d/err.$i" || { echo "$at: not called an unknown type"; return 1; }
      [ ! -s "$d/out.$i" ] && [ ! -s "$d/log.$i" ] || { echo "$at: printed or requested something"; return 1; }
    else
      [ "$(cat "$d/rc.$i")" -eq 0 ] || { echo "$at: exited $(cat "$d/rc.$i"): $(cat "$d/err.$i")"; return 1; }
      ! grep -qF "$bad" "$d/out.$i" "$d/err.$i" "$d/log.$i" || { echo "$at: the caller's spelling was printed"; return 1; }
      # A live unlink prints nothing; its type is in the History text it sends.
      grep -qiF "$type" "$d/out.$i" "$d/err.$i" "$d/log.$i" || { echo "$at: '$type' is not named"; return 1; }
    fi
  done
}

@test "AB#918: azuredevops refuses a malformed link type and prints no caller spelling, under LC_ALL=C" {
  links_check_spellings C
}

@test "AB#918: azuredevops refuses a malformed link type and prints no caller spelling, in a UTF-8 locale" {
  local loc; loc="$(links_utf8_locale)"
  [ -n "$loc" ] || skip "this machine has no UTF-8 locale (locale -a)"
  links_check_spellings "$loc"
}

@test "AB#918: azuredevops link_items without a link type is FAILED before any request and in DRY-RUN" {
  local op pat
  for op in link_items unlink_items; do
    for pat in dummy ''; do
      links_case "$BOARDS" azuredevops
      links_port AZDO_DISABLE_AAD= AZURE_DEVOPS_EXT_PAT="$pat" "$op" 7 9
      [ "$rc" -eq 2 ] || { echo "$op exited $rc: $(cat "$CASE_DIR/err")"; return 1; }
      grep -q "^ *ERROR: $op requires <from_id> <to_id> <link_type>" "$CASE_DIR/err" || { cat "$CASE_DIR/err"; return 1; }
      [ ! -s "$CASE_DIR/out" ] || { cat "$CASE_DIR/out"; return 1; }
      [ ! -s "$CASE_DIR/log" ] || { cat "$CASE_DIR/log"; return 1; }
    done
  done
}

# --- the caller's values in the other azuredevops requests ----------------------

# links_verify <record_verification's arguments> — it is no port operation, so it
# is called the way scripts/record-verification.sh does, exit status included.
links_verify() {
  rc=0
  # shellcheck disable=SC2016  # expanded by the inner shell
  links_env bash -c 'source "$0/port.sh"; record_verification "$@"; get_exit_status' "$BOARDS" "$@" \
    >"$CASE_DIR/out" 2>"$CASE_DIR/err" || rc=$?
}

# links_body <METHOD> — the bodies sent with it, in order.
links_body() { sed -n "s/^curl $1 [^ ]* //p" "$CASE_DIR/log"; }

@test "AB#918: azuredevops refuses an id that is no plain number, or none, before any request and in DRY-RUN" {
  links_case "$BOARDS" azuredevops
  # One shell for all calls, each in a subshell. For claim_item an exit of 1
  # would say that another runner won. "none" stands for a missing id.
  # shellcheck disable=SC2016  # expanded by the inner shell
  links_env AZDO_DISABLE_AAD= bash -c '
    source "$0/port.sh"; set +e; n=0
    for op in delete_item update_item add_comment claim_item; do
      for AZURE_DEVOPS_EXT_PAT in dummy ""; do
        for id in "$@"; do
          args=("$id"); [ "$op" != add_comment ] || args=("$id" text); [ "$id" != none ] || args=()
          n=$((n + 1)); : >"$STUB_LOG"
          out="$(set -e; "$op" ${args[@]+"${args[@]}"} 2>"$HOME/err")"; rc=$?
          [ "$rc" -eq 2 ] && [ -z "$out" ] && [ ! -s "$STUB_LOG" ] && grep -q "^ *ERROR: $op .* must be a plain integer" "$HOME/err" \
            || echo "$op $id (PAT: $AZURE_DEVOPS_EXT_PAT) exited $rc: $out $(cat "$HOME/err" "$STUB_LOG")"
        done
      done
    done
    echo "checked $n"' "$BOARDS" '7?destroy=true&api-version=7.1&x=' 7/../8 $'7\n8' '' none >"$CASE_DIR/out"
  [ "$(cat "$CASE_DIR/out")" = "checked 40" ] || { cat "$CASE_DIR/out"; return 1; }
}

@test "AB#918: azuredevops record_verification requests no id that is not a plain number" {
  local id
  for id in 'REQ-7 8' REQ-; do
    links_case "$BOARDS" azuredevops
    links_verify "$id" Pass v1 Test 2026-01-01 "" ""
    [ "$rc" -eq 1 ] && grep -q 'SUMMARY: 1 error' "$CASE_DIR/err" || { echo "'$id' exited $rc: $(cat "$CASE_DIR/err")"; return 1; }
    [ ! -s "$CASE_DIR/log" ] || { cat "$CASE_DIR/log"; return 1; }
  done

  # A child link whose URL ends in more than an id is passed over; the next is used.
  links_case "$BOARDS" azuredevops
  jq -n '{id: 7, rev: 1, fields: {"System.WorkItemType": "Agent Requirement Delivery"}, relations: [("8?bypassRules=true&x=", "9")
    | {rel: "System.LinkTypes.Hierarchy-Forward", url: "https://dev.azure.com/o/p/_apis/wit/workItems/\(.)"}]}' >"$CASE_DIR/item.json"
  links_verify REQ-7 Pass v1 Test 2026-01-01 "" ""
  [ "$rc" -eq 0 ] || { cat "$CASE_DIR/err"; return 1; }
  ! grep -q bypassRules "$CASE_DIR/log" || { cat "$CASE_DIR/log"; return 1; }
  grep -qF "curl PATCH $(links_azdo_items)9?api-version=" "$CASE_DIR/log" || { cat "$CASE_DIR/log"; return 1; }
}

# Ends a JSON string, or a WIQL one, and goes on as more of the request.
LINKS_CRAFTED='a\b"},{"op":"add","path":"/fields/System.Title","value":"x'\'' OR '\''1'\''='\''1'

@test "AB#918: azuredevops claim_item sends owner and runner id as data, after a numeric test of /rev" {
  local who rev
  for who in dev@example.com "$LINKS_CRAFTED"; do
    links_case "$BOARDS" azuredevops
    echo '{"id":7,"rev":4,"fields":{"System.State":"New"}}' >"$CASE_DIR/item.json"
    links_port RUNNER_ID="$who" claim_item 7 "$who"
    [ "$rc" -eq 0 ] || { cat "$CASE_DIR/err"; return 1; }
    links_body PATCH | jq -s -e --arg who "$who" '. == [[
      {op: "test", path: "/rev", value: 4},
      {op: "add", path: "/fields/System.State", value: "InDevelopment"},
      {op: "add", path: "/fields/System.AssignedTo", value: $who},
      {op: "add", path: "/fields/System.History", value: "Claimed by \($who)"}]]' >/dev/null || { cat "$CASE_DIR/log"; return 1; }
  done

  # The revision comes from the board; anything but an integer is not written.
  for rev in '"4},{\"op\":\"remove\",\"path\":\"/relations/0\""' '"4"' null; do
    links_case "$BOARDS" azuredevops
    printf '{"id":7,"rev":%s,"fields":{"System.State":"New"}}' "$rev" >"$CASE_DIR/item.json"
    links_port claim_item 7 dev@example.com
    [ "$rc" -eq 2 ] && [ -z "$(links_body PATCH)" ] || { echo "rev $rev: exited $rc, sent $(links_body PATCH)"; return 1; }
  done
}

@test "AB#918: azuredevops record_verification and list_items send the caller's values as data" {
  local v
  for v in plain "$LINKS_CRAFTED"; do
    links_case "$BOARDS" azuredevops
    jq -n '{id: 7, rev: 1, fields: {"System.WorkItemType": "Agent Requirement Delivery"},
      relations: [{rel: "System.LinkTypes.Hierarchy-Forward", url: "https://dev.azure.com/o/p/_apis/wit/workItems/9"}]}' >"$CASE_DIR/item.json"
    links_verify REQ-7 "$v" "$v" "$v" "$v" "$v" "$v"
    [ "$rc" -eq 0 ] || { cat "$CASE_DIR/err"; return 1; }
    links_body PATCH | jq -s -e --arg v "$v" --arg c "$(links_config AZDO_COMPONENT)" \
      --arg url "$(links_azdo_items)$(links_config AZDO_COMPONENT_ID)" --slurpfile p "$BOARDS/default-process.json" '
      $p[0].fields as $f | . == [
        ([["System.State", $p[0].states.rdFailing], [$f.verificationResult, $v], [$f.verificationMethod, $v], [$f.verificationDate, $v],
          [$f.verificationVersion, $v], [$f.targetComponentId, $c], [$f.pipelineUrl, $v], [$f.pipelineId, $v]]
         | map({op: "add", path: "/fields/\(.[0])", value: .[1]})),
        [{op: "add", path: "/relations/-", value: {rel: "System.LinkTypes.Related", url: $url, attributes: {comment: "Component link"}}}]]' \
      >/dev/null || { cat "$CASE_DIR/log"; return 1; }

    # In WIQL a quote inside a literal is written twice.
    links_case "$BOARDS" azuredevops
    links_port list_items "$v" "$v"
    [ "$rc" -eq 0 ] || { cat "$CASE_DIR/err"; return 1; }
    links_body POST | jq -e --arg v "$v" '($v | split("\u0027") | join("\u0027\u0027")) as $lit
      | .query | endswith("[System.WorkItemType] = \u0027\($lit)\u0027 AND [System.State] = \u0027\($lit)\u0027")' >/dev/null \
      || { cat "$CASE_DIR/log"; return 1; }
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
