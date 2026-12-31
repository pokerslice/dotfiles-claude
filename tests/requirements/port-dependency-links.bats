#!/usr/bin/env bats
# @verifies REQ-1136
#
# AB#1135 — the board port records that one work item must land before another,
# reads that order back, and refuses a circular one (REQ-1136), under the port
# contract (REQ-509). Selecting and claiming work are not covered here.
#
# The names these tests fix. `link_items <from> <to> <type>` says what `from` is
# to `to`, as for Parent and Child:
#   Predecessor  from must land before to
#   Successor    from must land after to (the same link, ends swapped)
# On the mock, get_relations answers with what the ASKED item is to the other,
# as it does for Parent and Child: after `link_items a b Predecessor`, a reads
# {"type":"Predecessor","id":b} and b reads {"type":"Successor","id":a}.
#
# Azure DevOps is the other way round in its relation names: a relation's rel
# says what the TARGET is, so "from must land before to" is
# System.LinkTypes.Dependency-Forward (Successor) on from, or -Reverse on to.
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
  write_stubs
}

# --- request-recording stubs --------------------------------------------------

# One line per call in $STUB_LOG, starting with the tool's name. No header or
# curl config is logged: they carry the credential.
#   curl <METHOD> <URL> <BODY>   a GET of work item N answers an item N with no
#                                relations
#   gh <argv>                    issue #N of O/R has node id I_O/R#N
write_stubs() {
  local tool
  cat >"$STUBDIR/curl" <<'SH'
#!/bin/bash
method="" out=/dev/null data="" has_data="" url=""
while [ $# -gt 0 ]; do
  case "$1" in
    -X) method="$2"; shift 2 ;;
    -o) out="$2"; shift 2 ;;
    -d|--data|--data-binary) data="$2" has_data=1; shift 2 ;;
    -K) [ "$2" != - ] || cat >/dev/null; shift 2 ;;
    -w|-H) shift 2 ;;
    -*) shift ;;
    *) url="$1"; shift ;;
  esac
done
[ -n "$method" ] || { if [ -n "$has_data" ]; then method=POST; else method=GET; fi; }
printf 'curl %s %s %s\n' "$method" "${url//$'\n'/ }" "${data//$'\n'/ }" >>"$STUB_LOG"
id="$(printf '%s' "$url" | sed -n 's|.*/[Ww]ork[Ii]tems/\([0-9][0-9]*\).*|\1|p')"
if [ "$method" = GET ]; then
  printf '{"id":%s,"rev":1,"fields":{},"relations":[]}' "${id:-0}" >"$out"
else
  echo '{}' >"$out"
fi
printf '200'
SH
  cat >"$STUBDIR/gh" <<'SH'
#!/bin/bash
argv="$*" o="" r="" n="" i=""
for a in "$@"; do
  case "$a" in o=*|owner=*) o="${a#*=}" ;; r=*|repo=*) r="${a#*=}" ;; n=*|number=*) n="${a#*=}" ;; i=*) i="${a#*=}" ;; esac
done
printf 'gh %s\n' "${argv//$'\n'/ }" >>"$STUB_LOG"
case "$argv" in
  "auth status"|"issue comment "*) exit 0 ;;
  # As GitHub does, the answer names the issue that was changed.
  "api graphql "*mutation*"addBlockedBy("*) printf '{"data":{"addBlockedBy":{"issue":{"number":%s}}}}\n' "${i##*#}" ;;
  "api graphql "*mutation*) echo '{"data":{}}' ;;
  "api graphql "*) printf '{"data":{"repository":{"issue":{"id":"I_%s","repository":{"nameWithOwner":"%s"},"parent":null,"blockedBy":{"totalCount":0,"nodes":[]},"blocking":{"totalCount":0,"nodes":[]},"projectItems":{"nodes":[{"id":"PVTI_%s","project":{"id":"PVT_order"},"fieldValueByName":null}]}}}}}\n' "$o/$r#$n" "$o/$r" "$o/$r#$n" ;;
  *) echo "unexpected gh call: $argv" >&2; exit 1 ;;
esac
SH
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

# new_case <platform> — a fresh board: its own state, log and board.env.
new_case() {
  local key
  CASE_PLATFORM="$1"
  CASE_DIR="$(mktemp -d "${BATS_TEST_TMPDIR}/case.XXXXXX")"
  : >"$CASE_DIR/log"
  {
    echo "BOARD_PLATFORM=$CASE_PLATFORM"
    for key in $(board_contract_config_keys "$CASE_PLATFORM" required 2>/dev/null); do
      case "$key" in
        GITHUB_PROJECT_ID) echo "$key=PVT_order" ;;
        *_ID) echo "$key=1" ;;
        *) echo "$key=order-$key" ;;
      esac
    done
  } >"$CASE_DIR/board.env"
}

# port <op> [args...] — call the port on the current case. Leaves the exit code
# in $rc and the streams in $CASE_DIR/out and $CASE_DIR/err.
port() {
  rc=0
  env -i PATH="$STUBDIR:$PATH" HOME="$CASE_DIR" TMPDIR="$CASE_DIR" RUNNER_ID=order-test \
    BOARD_CONFIG="$CASE_DIR/board.env" MOCK_BOARD_STATE="$CASE_DIR/mock.json" \
    STUB_LOG="$CASE_DIR/log" STUB_ITEM="$CASE_DIR/item.json" \
    AZDO_DISABLE_AAD=1 AZURE_DEVOPS_EXT_PAT=dummy \
    bash "$BOARDS/port.sh" "$@" >"$CASE_DIR/out" 2>"$CASE_DIR/err" || rc=$?
}

# --- mock board ---------------------------------------------------------------

# new_item <title> — create a Story on the current mock case; its id in $id.
new_item() {
  port create_item "Agent Enabled User Story" "$1"
  [ "$rc" -eq 0 ] || { echo "create_item exited $rc: $(cat "$CASE_DIR/err")"; return 1; }
  id="$(cat "$CASE_DIR/out")"
}

# records <from> <to> <type> — link_items must report PERFORMED.
records() {
  port link_items "$1" "$2" "$3"
  [ "$rc" -eq 0 ] || { echo "link_items $1 $2 $3 exited $rc: $(cat "$CASE_DIR/err")"; return 1; }
}

# reads <id> <expected-json> — what get_relations answers, order ignored.
reads() {
  local got want
  port get_relations "$1"
  [ "$rc" -eq 0 ] || { echo "get_relations $1 exited $rc: $(cat "$CASE_DIR/err")"; return 1; }
  got="$(jq -cS 'sort_by([.id, .type])' "$CASE_DIR/out")" || return 1
  want="$(jq -cS 'sort_by([.id, .type])' <<<"$2")" || return 1
  [ "$got" = "$want" ] || { echo "item $1 reads $got, expected $want"; return 1; }
}

stored_relations() { jq -cS '.relations' "$CASE_DIR/mock.json"; }

# refuses <from> <to> <type> — neither PERFORMED (0) nor UNSUPPORTED (2), and
# the recorded order stays as it was.
refuses() {
  local before after
  before="$(stored_relations)" || return 1
  port link_items "$1" "$2" "$3"
  [ "$rc" -eq 1 ] || [ "$rc" -eq 3 ] \
    || { echo "link_items $1 $2 $3 was not refused: exited $rc: $(cat "$CASE_DIR/err")"; return 1; }
  after="$(stored_relations)" || return 1
  [ "$after" = "$before" ] \
    || { echo "link_items $1 $2 $3 was refused, but the order changed from $before to $after"; return 1; }
}

# --- what reached a live platform --------------------------------------------

# writes_<platform> — every call of the current case that is not a read.
writes_azuredevops() {
  grep -vE '^(curl GET |az account get-access-token)' "$CASE_DIR/log" || true
}

writes_github() {
  local line
  while IFS= read -r line; do
    case "$line" in
      "gh auth status"|"gh issue view "*) ;;
      "gh api graphql "*mutation*) echo "$line" ;;
      "gh api graphql "*) ;;
      *) echo "$line" ;;
    esac
  done <"$CASE_DIR/log"
}

# azdo_order — the one order the recorded write states, as "<first> <then>".
# Anything but a single PATCH adding a single Dependency relation is an error.
azdo_order() {
  local writes tool method url body item rel other
  writes="$(writes_azuredevops)"
  [ -n "$writes" ] && [ "$(wc -l <<<"$writes")" -eq 1 ] \
    || { echo "expected one write, got: ${writes:-none}"; return 1; }
  read -r tool method url body <<<"$writes"
  item="$(sed -n 's|.*/[Ww]ork[Ii]tems/\([0-9][0-9]*\)?.*|\1|p' <<<"$url")"
  [ "$tool $method" = "curl PATCH" ] && [ -n "$item" ] \
    || { echo "not a work-item PATCH: $writes"; return 1; }
  jq -e 'all(.[]; (.op == "add" and .path == "/relations/-") or .op == "test" or .path == "/fields/System.History")
         and ([.[] | select(.path == "/relations/-")] | length == 1)' <<<"$body" >/dev/null \
    || { echo "the PATCH does more, or less, than add one relation: $body"; return 1; }
  rel="$(jq -r '.[] | select(.path == "/relations/-") | .value.rel' <<<"$body")"
  other="$(jq -r '.[] | select(.path == "/relations/-") | .value.url | split("/")[-1]' <<<"$body")"
  case "$rel" in
    System.LinkTypes.Dependency-Forward) echo "$item $other" ;;
    System.LinkTypes.Dependency-Reverse) echo "$other $item" ;;
    *) echo "not a dependency relation: $rel"; return 1 ;;
  esac
}

# --- tests ----------------------------------------------------------------------

# @verifies REQ-1136
@test "REQ-1136: A dependency is recorded on the board and can be read back" {
  local first second other third fourth
  new_case mock
  new_item "lands first"; first="$id"
  new_item "needs the first"; second="$id"
  new_item "unrelated"; other="$id"

  records "$first" "$second" Predecessor
  reads "$first"  "[{\"type\":\"Predecessor\",\"id\":$second}]"
  reads "$second" "[{\"type\":\"Successor\",\"id\":$first}]"
  reads "$other"  '[]'

  # The same order named from the other end is already recorded: one link still.
  records "$second" "$first" Successor
  reads "$first"  "[{\"type\":\"Predecessor\",\"id\":$second}]"
  reads "$second" "[{\"type\":\"Successor\",\"id\":$first}]"

  # Recorded from the dependent item's side first, it reads the same way.
  new_item "needs the fourth"; third="$id"
  new_item "lands before the third"; fourth="$id"
  records "$third" "$fourth" Successor
  reads "$third"  "[{\"type\":\"Successor\",\"id\":$fourth}]"
  reads "$fourth" "[{\"type\":\"Predecessor\",\"id\":$third}]"
}

# @verifies REQ-1136
@test "REQ-1136: A circular order is refused - directly, through a third item, or onto itself" {
  local a b c
  new_case mock
  new_item a; a="$id"
  new_item b; b="$id"
  new_item c; c="$id"

  # a lands before b: b depends on a. Recorded first, so that each refusal below
  # is about the circle and not about the link type.
  records "$a" "$b" Predecessor
  reads "$b" "[{\"type\":\"Successor\",\"id\":$a}]"

  # ...and a cannot then depend on b, however it is spelled.
  refuses "$b" "$a" Predecessor
  refuses "$a" "$b" Successor

  # a before b before c: c cannot come before a.
  records "$b" "$c" Predecessor
  refuses "$c" "$a" Predecessor
  refuses "$a" "$c" Successor

  refuses "$a" "$a" Predecessor

  # A second path in the same direction is no circle.
  records "$a" "$c" Predecessor
}

# @verifies REQ-509
@test "REQ-509: The contract is normative and versioned - the order link types are declared, at a later version" {
  local types version major minor
  types="$(_board_contract_table link-types | _board_contract_cell 1)"
  grep -qx Predecessor <<<"$types" || { echo "Predecessor is not declared: $types"; return 1; }
  grep -qx Successor <<<"$types" || { echo "Successor is not declared: $types"; return 1; }
  # New link types are new obligations on every adapter: more than a patch, and
  # nothing is removed or reshaped, so not a major.
  version="$(board_contract_version)"
  major="${version%%.*}"
  minor="${version#*.}"; minor="${minor%%.*}"
  [ "$major" -eq 1 ] && [ "$minor" -ge 2 ] \
    || { echo "contract version $version does not show the change from 1.1.0"; return 1; }
}

# The mock and Azure DevOps can express an order, so they must record it. Any
# other platform may instead say UNSUPPORTED and write nothing.
# @verifies REQ-509
@test "REQ-509: Every adapter answers the whole contract - an order link is recorded or reported unsupported" {
  local adapters adapter platform type from to first then_ got writes a b bad=0 n=0
  adapters="$(board_adapter_files "$BOARDS")"
  while IFS= read -r adapter; do
    platform="$(basename "$adapter" .sh)"
    for type in Predecessor Successor; do
      n=$((n + 1))
      new_case "$platform"
      from=7 to=9
      if [ "$platform" = mock ]; then
        new_item from; from="$id"
        new_item to; to="$id"
      fi
      case "$type" in
        Predecessor) first="$from" then_="$to" ;;
        Successor)   first="$to" then_="$from" ;;
      esac
      port link_items "$from" "$to" "$type"

      if [ "$rc" -eq 2 ] && [ "$platform" != mock ] && [ "$platform" != azuredevops ]; then
        grep -q '^ *UNSUPPORTED: ' "$CASE_DIR/err" \
          || { echo "$platform $type: exit 2 without saying UNSUPPORTED: $(cat "$CASE_DIR/err")"; bad=1; continue; }
        writes="$("writes_$platform")"
        [ -z "$writes" ] || { echo "$platform $type: said UNSUPPORTED but wrote: $writes"; bad=1; }
        continue
      fi
      [ "$rc" -eq 0 ] || { echo "$platform $type: exited $rc: $(cat "$CASE_DIR/err")"; bad=1; continue; }

      case "$platform" in
        mock)
          a="$([ "$type" = Predecessor ] && echo Predecessor || echo Successor)"
          b="$([ "$type" = Predecessor ] && echo Successor || echo Predecessor)"
          reads "$from" "[{\"type\":\"$a\",\"id\":$to}]" || bad=1
          reads "$to" "[{\"type\":\"$b\",\"id\":$from}]" || bad=1
          ;;
        azuredevops)
          got="$(azdo_order)" || { echo "$platform $type: $got"; bad=1; continue; }
          [ "$got" = "$first $then_" ] \
            || { echo "$platform $type: the board got the order '$got', not '$first $then_'"; bad=1; }
          ;;
        github)
          # PERFORMED means the relationship is on the board; a comment is text.
          writes="$(writes_github)"
          if ! grep -qE "^gh api graphql .*mutation" <<<"$writes" \
            || ! grep -qE "#$from([^0-9]|\$)" <<<"$writes" || ! grep -qE "#$to([^0-9]|\$)" <<<"$writes"; then
            echo "$platform $type: reported PERFORMED, but no mutation naming both issues: ${writes:-no write}"; bad=1
          fi
          ;;
        *) echo "$platform: this test cannot observe what it writes"; bad=1 ;;
      esac
    done
  done <<<"$adapters"
  [ "$n" -ge 6 ] || { echo "only $n adapter/type pairs were checked"; return 1; }
  [ "$bad" -eq 0 ]
}
