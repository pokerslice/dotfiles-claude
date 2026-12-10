#!/usr/bin/env bash
#
# governance-promotion.sh — REQ-644 "Promotion is verifiable and tracked" (AB#648).
#
# THE PROBLEM. Moving a repository up the governance ladder (R1 `adopting` ->
# R2 `governed`) is, mechanically, a one-line edit of `.claude/gate.json`. Done
# on a feeling, it claims a posture the repository cannot actually sustain —
# `landing=queue` with no queue, `coverage=gate` with no falsification habit —
# and the first drain under it fails in ways that get "fixed" by quietly
# lowering a dial again. So promotion has two halves:
#   1. ELIGIBILITY is answered mechanically, criterion by criterion, from
#      observable state — never from a judgement about how mature the repo is.
#   2. The change itself is DELIVERED AS A TRACKED WORK ITEM, never as drift.
#      This script never edits gate.json. When the repo is eligible it PRINTS a
#      proposed work item; `/refine` creates it (it owns board writes), and the
#      drain delivers it like any other change — reviewed, through the queue.
#      Printing rather than creating keeps this report-only, the same stance as
#      /audit-board: a checker that also mutates the board is a checker nobody
#      can run just to look.
# (Detecting the opposite move — a demotion — is not done here; AB#745.)
#
# THE CRITERIA live in PROMOTION_CRITERIA below — the one place they are
# written down — keyed by the TARGET profile. Today they are declared for
# `governed` (R2) only, which is the rung REQ-644 names. A target with no
# declared criteria is NEVER eligible here: "nothing to check" must not read
# as "passes". Declaring criteria for `regulated` (R3) is follow-up work.
#
#   requirements-adopted        verify-requirement-adoption.sh (the harness's
#                               copy) reports `adopted: true`: a requirements
#                               manifest exists and every requirement in it is
#                               named by a test, and vice versa.
#   forge-and-queue-provisioned forge.env loads through the harness's own parser
#                               (data, never sourced) and names a platform the
#                               harness has a REAL adapter for (the mock forge —
#                               or any adapter name that is the same file as it —
#                               is a test double, not a provisioned forge); the
#                               repo ships the integration queue
#                               (scripts/forge/queue.sh: non-empty, and it parses —
#                               `bash -n`, which reads it and runs nothing) and a
#                               gate artifact (scripts/queue-gate.json) that passes
#                               the queue's own acceptance predicate.
#   clean-drains N              the last N drains of THIS repo's component
#                               recorded on the board were clean — see BOARD
#                               HISTORY below.
#   coverage-gate               the resolved `dials.coverage` is `gate`: the repo
#                               already runs with falsification evidence
#                               REQUIRED, before it asks to be held to it.
#
# WHERE N COMES FROM. The third field of the criterion's row in
# PROMOTION_CRITERIA — a harness constant, deliberately NOT read from the
# target's gate.json or from a flag: a repository does not get to choose how
# much evidence its own promotion needs.
#
# BOARD HISTORY. Read only through the board port (`--board`, default
# `~/.claude/boards/port.sh`) — `list_items <Story type>` then `get_comments
# <id>` per Story; never a raw board CLI. A drain stamps each Story in its batch
# with one-line comments (home/skills/drain/references/board-ops.md § Batch
# outcome markers):
#     [drain-batch] <batch-id> claimed | delivered | rejected | blocked
# where <batch-id> is `drain-<UTC yyyymmddThhmmssZ>-<component slug>`, minted by
# `--mint-batch-id` below (drain SKILL.md § 0), so the writer of the id and this
# reader share ONE slug function; `--check-batch-id` is the one validator the
# drain runs on an id before every stamp.
#   * PER COMPONENT. `list_items` is board-wide, and one board commonly hosts
#     several components. Only batches whose slug equals THIS repo's slug count;
#     another component's drains — clean or not — neither qualify nor reset this
#     one, PROVIDED the two slugs differ. The slug is derived from the identity
#     the BOARD PLATFORM scopes by, chosen by BOARD_PLATFORM (never by whichever
#     variable happens to be set, so a stray AZDO_COMPONENT in the operator's
#     environment cannot move a GitHub board's history):
#       azuredevops  <AZDO_COMPONENT folded>-<AZDO_COMPONENT_ID>. The id (digits,
#                    carried verbatim) IS the identity — work-item ids are unique
#                    — and the name is only a label, so folding or truncating
#                    the label loses nothing. Renaming the component keeps the
#                    id but changes the slug, which restarts the streak (fails
#                    safe: fewer drains counted, never more).
#       github       <GITHUB_OWNER folded>.<GITHUB_REPO folded>, lowercased first
#                    (GitHub names are case-insensitive).
#       anything else, or no board.env: the repository's name (the last path
#                    segment of the origin URL, query and fragment stripped,
#                    else the directory name).
#     "Folded" is: lowercase ASCII letters and digits, every other run of bytes
#     one '-', no leading/trailing '-', truncated to a fixed length. For github
#     and the repository name, whenever folding or truncation was LOSSY (the
#     folded text is not the identity itself), `_<10 hex of
#     sha256(identity)>` is appended (azuredevops needs none: the id is carried
#     verbatim) — '_' and '.' never
#     occur in a folded part, so a lossless slug and a hashed one cannot
#     coincide, and `foo_bar` / `Foo-Bar` / two long names with a common prefix
#     stay apart. What this does NOT separate: two repositories of the same
#     name on one board of a platform with no component identity (neither
#     azuredevops nor github) — they share a slug and so a history.
#   * CLEAN. A batch is clean when every Story carrying its id has a `delivered`
#     marker and no `rejected` or `blocked` marker. A Story claimed and never
#     resolved (a crash, a drain still running) makes its batch NOT clean.
#   * STREAK. Batches are ordered by id (the timestamp sorts), newest first; the
#     criterion counts CONSECUTIVE clean batches from the newest: a single
#     unclean drain resets it.
#   * NOT YET. A batch id timestamped more than 5 minutes past now (clock skew)
#     is not counted at all: a forged future-dated id would otherwise sit at the
#     head of the streak forever.
#   * NO MARKERS. History written before these markers existed counts as no
#     drains at all, and the evidence says so — the criterion fails rather than
#     inferring drains from prose.
#
# Board comments are UNTRUSTED. The port sanitizes them; this script matches
# only an anchored, fixed grammar (after stripping HTML tags an adapter may
# wrap a comment in), so prose that merely mentions a marker counts for
# nothing. Residual, stated: anyone who can comment on a Story can FORGE a
# marker — on a public GitHub repository that is any GitHub account. The
# consequence is bounded by design — a forged history can at most produce a
# PROPOSED work item, which a human then reviews; it can never change
# gate.json. Pinning markers to the operator's identity IS possible where the
# adapter reports a comment's author (the GitHub adapter returns
# `author.login`; Azure DevOps returns an author too; only the mock returns
# null) — it is simply not done here yet, and the evidence does not claim it.
# Whoever can delete comments or Stories can also SUPPRESS a `blocked` or
# `rejected` marker and so un-dirty a batch; the same bound applies.
#
# THE MOCKS. `FORGE_PLATFORM=mock` and `BOARD_PLATFORM=mock` are the harness's
# test doubles: a repo "provisioned" with them has no forge and no board, and
# fails the criterion that reads them. "The mock" is decided by FILE, not by
# spelling: a platform name must match ^[a-z0-9][a-z0-9_-]*$ (anything else —
# `Mock`, `./mock` — is not a platform at all, and the criterion is unknown),
# and any adapter that is the same file as mock.sh (`-ef`: a symlinked alias, a
# hard link, a case-insensitive filesystem) IS the mock. The suite needs them to
# count, so GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1 accepts them — a
# TEST-ONLY override, named in every piece of evidence it touched and in the
# report's `.test_only_mock_override`, so a report produced under it can never
# pass for a real one.
#
# READ-ONLY. The checker makes only reads (list_items, get_comments). It passes
# BOARD_DRY_RUN=1 to the port ONLY for the mock adapter, whose one write-on-read
# (it upgrades an older board's vocabulary in place) then happens in memory
# only. A real adapter never gets the flag: under it the GitHub adapter's
# `list_items` announces a dry run and answers `[]` without reading the board
# (docs/board-port.md § Per-adapter authority: the list/query reads are not yet
# covered by the "reads never gate on BOARD_DRY_RUN" rule), which would read as
# an empty board.
#   * ZERO STORIES IS UNKNOWN. For the same reason, a configured board whose
#     `list_items` answers no Stories at all is `unknown`, never `fail`: that
#     answer is indistinguishable from an unauthenticated or stubbed read (Azure
#     DevOps with no credential answers an empty list too).
#
# TRUST IN THE TARGET REPO. Since AB#742 board.env is data: the board's loader
# parses it with a key allowlist and never executes it, refuses a BOARD_PLATFORM
# that is not a name, and port.sh sources only a shipped (marked) adapter.
# clean-drains therefore no longer runs the target repository's board.env as
# code, but board.env still decides WHICH board and component the port reads. Detecting the mock by FILE guards against
# MIS-PROVISIONING (a repo pointed at a test double by mistake); it is no
# defence against a hostile board.env that points the port at a board answering
# whatever its owner wrote. Likewise, "a resuming drain never takes its batch id
# from a comment" (drain SKILL.md) is a skill instruction, not enforced by code
# here — the same kind of residual as AB#684.
# DEFERRED: AB#748 pin markers to operator author; readonly BOARD_PORT_DIR before board.env
# DEFERRED: AB#762 stale "board.env is sourced" text in docs/security.md + audit-board SKILL; runtime-currency proviso; platform-regex test gap
#
# OUTPUT. Everything printed passes through inert() (C0 and DEL removed, every
# byte >= 0x80 replaced with '?', so it is pure ASCII) or is JSON written with
# `jq -a` (all non-ASCII escaped), so a hostile repo path, forge.env key or
# board.env value cannot reach the terminal as a control sequence or a
# reordering mark.
#
# Usage:
#   governance-promotion.sh [--repo <dir>] [--to <profile>] [--board <port.sh>]
#                           [--max-stories <n>]
#       Check promotion eligibility. JSON report on stdout; a human table and
#       the proposed work item on stderr. --to defaults to the profile one rung
#       above the current one. --max-stories bounds the board scan (default
#       500); a board with more Stories than that cannot be fully read and the
#       drain criterion reports `unknown` rather than guessing.
#   governance-promotion.sh --drain-history [--repo <dir>] [--board <port.sh>]
#                           [--max-stories <n>]
#       Answer the clean-drains criterion ALONE and print it as JSON — this
#       repo's component, its batches newest first, the streak, and what was
#       ignored. For "why is clean-drains failing?"; never a verdict.
#   governance-promotion.sh --mint-batch-id [--repo <dir>] [--board <port.sh>]
#       Print a fresh batch id for this repo's component on stdout:
#       drain-<UTC yyyymmddThhmmssZ>-<slug>. The drain mints its BATCH_ID here.
#   governance-promotion.sh --check-batch-id <id> [--repo <dir>] [--board <port.sh>]
#       Validate a batch id before it is used: it must be exactly
#       drain-<valid UTC yyyymmddThhmmssZ>-<THIS repo's slug>, and dated no later
#       than now + 300 s. Prints nothing on stdout. The drain runs this on its
#       BATCH_ID before EVERY stamp (drain SKILL.md § 0 step 8).
#
# Exit:
#   0   ELIGIBLE — every criterion passed; a proposed work item is printed.
#       --drain-history: the history was read (`.status` is pass or fail).
#       --mint-batch-id: the id was printed.
#       --check-batch-id: the id is valid for this repo.
#   3   NOT ELIGIBLE — a criterion failed (even when another could not be
#       answered: one definite failure already decides the verdict), no
#       criteria are declared for the target, or the repo is at the top rung.
#       --check-batch-id: the id is INVALID (empty, malformed, another
#       component's, or future-dated).
#   64  usage error, or the wrong shell
#   65  cannot determine (fail closed): no criterion failed but at least one
#       could not be answered (an unreadable board, a port that failed, an
#       unresolvable posture), or a prerequisite is missing. --mint-batch-id /
#       --check-batch-id: this repo's slug could not be derived.
#   Any other status is NOT a pass.

if [ -z "${BASH_VERSION:-}" ]; then
  echo "governance-promotion.sh requires bash (run it with bash, not sh/dash/zsh)" >&2
  exit 64
fi
if shopt -qo posix 2>/dev/null; then
  echo "governance-promotion.sh requires bash, not POSIX mode (use 'bash governance-promotion.sh')" >&2
  exit 64
fi

set -euo pipefail

# <target-profile>|<criterion-id>|<parameter>|<what it asks>
PROMOTION_CRITERIA='governed|requirements-adopted||a requirements manifest and requirement annotations are present
governed|forge-and-queue-provisioned||the forge port and the integration queue are provisioned
governed|clean-drains|3|the most recent consecutive drains of this component recorded on the board were clean
governed|coverage-gate||falsification coverage already resolves to gate'

# Allowed clock skew, in seconds, before a batch id counts as future-dated.
FUTURE_SKEW_SECONDS=300

# inert <text> — one terminal-inert, pure-ASCII line: CR/LF/TAB become spaces,
# the other C0 controls and DEL are removed, and EVERY byte >= 0x80 becomes '?'.
# Mapping bytes one-for-one (never deleting a multi-byte sequence) leaves
# nothing to reassemble: deleting `\302\233` from `\302\302\233\233` would
# leave a new `\302\233` (a C1 CSI) behind. So no C1 control, bidi control,
# LS/PS or BOM can survive, in any encoding. Byte-wise under LC_ALL=C, so the
# result does not depend on the locale. Self-contained because this runs before
# the harness root is resolved (a usage error already prints a caller-supplied
# argument).
inert() {
  printf '%s' "$1" \
    | LC_ALL=C tr '\n\t\r' '   ' \
    | LC_ALL=C tr -d '\000-\037\177' \
    | LC_ALL=C tr '\200-\377' '?'
}

say() { printf 'governance-promotion: %s\n' "$(inert "$1")" >&2; }
stop() { say "CANNOT DETERMINE - $1"; exit 65; }
usage_error() { say "$1"; exit 64; }

san() {
  local s cut
  s="$(inert "$1")"
  cut="$(printf '%s' "$s" | LC_ALL=C cut -c1-120)"
  if [ "${#s}" -gt "${#cut}" ]; then printf '%s...' "$cut"; else printf '%s' "$cut"; fi
}

# slug_fold <text> <max> — one part of a batch-id slug: lowercase ASCII letters and
# digits, every other run of bytes a single '-', no leading/trailing '-', at
# most <max> characters. Never contains '.' or '_' (see slug_join).
slug_fold() {
  local s
  s="$(printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]' | LC_ALL=C tr -c 'a-z0-9' '-' | tr -s '-')"
  s="${s#-}"
  s="$(printf '%s' "$s" | cut -c1-"$2")"
  s="${s%-}"
  printf '%s' "$s"
}

# lower <text> — ASCII lowercase only.
lower() { printf '%s' "$1" | LC_ALL=C tr '[:upper:]' '[:lower:]'; }

# short_hash <text> — the first 10 hex digits of sha256(<text>).
short_hash() {
  local h
  if command -v sha256sum >/dev/null 2>&1; then h="$(printf '%s' "$1" | sha256sum)" || return 1
  elif command -v shasum >/dev/null 2>&1; then h="$(printf '%s' "$1" | shasum -a 256)" || return 1
  else return 1; fi
  h="${h%% *}"
  [[ "$h" =~ ^[0-9a-f]{64}$ ]] || return 1
  printf '%s' "${h:0:10}"
}

mock_allowed() { [ "${GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK:-}" = 1 ]; }
MOCK_NOTE=' [mock accepted only because GOVERNANCE_PROMOTION_TEST_ONLY_ALLOW_MOCK=1 - a test-only override, not a provisioned platform]'

resolve_self() {
  local src="$1" dir target n=0
  while [ -L "$src" ]; do
    n=$((n + 1))
    [ "$n" -le 40 ] || return 1
    target="$(readlink -n "$src" && printf x)" || return 1
    target="${target%x}"
    case "$target" in
      /*) src="$target" ;;
      *) dir="$(cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P)" || return 1
         src="$dir/$target" ;;
    esac
  done
  dir="$(cd -P -- "$(dirname -- "$src")" 2>/dev/null && pwd -P)" || return 1
  printf '%s/%s' "$dir" "$(basename -- "$src")"
}

# The queue's own acceptance predicate for scripts/queue-gate.json, as written
# in scripts/forge/queue.sh (_queue_resolve_gate). Kept identical by a test in
# tests/harness/governance-promotion.bats, which fails if the two texts diverge.
# shellcheck disable=SC2016
JQ_QUEUE_GATE_OK='(.schema == "queue-gate/v1") and (.gate | type == "string") and (.gate | length > 0)'

# One Story's get_comments answer (slurped: it must be exactly ONE JSON array)
# -> one marker event per line: {batch, ts, slug, what, item}.
# shellcheck disable=SC2016
JQ_STORY_MARKERS='
  if length == 1 and (.[0] | type) == "array" then
    .[0][] | (.text // "") | tostring
    | gsub("<[^>]*>"; "") | gsub("\\A\\s+|\\s+\\z"; "")
    | capture("\\A\\[drain-batch\\] (?<batch>drain-(?<ts>[0-9]{8}T[0-9]{6}Z)(-(?<slug>[A-Za-z0-9._-]{1,64}))?) (?<what>claimed|delivered|rejected|blocked)\\z")?
    | {batch, ts, slug, what, item: $id}
  else error("get_comments did not answer exactly one JSON array") end'

# Every Story's events (slurped) -> the clean-drains criterion's answer.
# shellcheck disable=SC2016
JQ_HISTORY='
  (now + $skew | strftime("%Y%m%dT%H%M%SZ")) as $limit
  | . as $all
  | [ $all[] | select(.slug == $slug) ] as $mine
  | [ $all[] | select(.slug != $slug) | .batch ] | unique as $others
  | [ $mine[] | select(.ts > $limit) | .batch ] | unique as $future
  | [ $mine[] | select(.ts <= $limit) ]
  | group_by(.batch)
  | map({ batch: .[0].batch,
          stories: (group_by(.item) | map(
            (map(.what)) as $w
            | { item: .[0].item,
                outcome: (if ($w | index("rejected")) != null then "rejected"
                          elif ($w | index("blocked")) != null then "blocked"
                          elif ($w | index("delivered")) != null then "delivered"
                          else "unresolved" end) })) })
  | map(.clean = all(.stories[]; .outcome == "delivered"))
  | sort_by(.batch) | reverse
  | . as $batches
  | (reduce $batches[] as $b ({n: 0, broken: false};
       if .broken then . elif $b.clean then .n += 1 else .broken = true end) | .n) as $streak
  | ( [ (if ($future | length) > 0 then "\($future | length) future-dated batch id(s) ignored" else empty end),
        (if ($others | length) > 0 then "\($others | length) batch(es) of other components ignored" else empty end) ]
      | if length > 0 then "; " + join("; ") else "" end ) as $ignored
  | { id: "clean-drains",
      status: (if $streak >= $need then "pass" else "fail" end),
      evidence: (
        (if ($all | length) == 0 then
           "no [drain-batch] markers found; drains before markers existed are not counted (\($total) Stories read)"
         elif ($batches | length) == 0 and ($future | length) == 0 then
           "no [drain-batch] markers for component \"\($slug)\" (\($others | length) batch(es) of other components ignored)"
         else
           "\($streak) consecutive clean drain(s) of component \"\($slug)\", \($need) required (\($batches | length) recorded on \($total) Stories)" + $ignored
         end) + $note),
      observed: { component: $slug, component_source: $source, board_platform: $platform, stories: $total,
                  batches: [ $batches[] | {batch, clean, stories: (.stories | length),
                             unclean: [.stories[] | select(.outcome != "delivered") | "\(.item):\(.outcome)"]} ],
                  streak: $streak,
                  ignored: { future_dated: $future, other_component_batches: ($others | length) } } }'

# -----------------------------------------------------------------------------
# CLI
# -----------------------------------------------------------------------------
mode="check"
repo="."
target=""
board="${HOME:-}/.claude/boards/port.sh"
max_stories=500
check_id=""
while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)  [ "$#" -ge 2 ] || usage_error "--repo needs a directory"; repo="$2"; shift 2 ;;
    --to)    [ "$#" -ge 2 ] || usage_error "--to needs a profile name"; target="$2"; shift 2 ;;
    --board) [ "$#" -ge 2 ] || usage_error "--board needs the board port's path"; board="$2"; shift 2 ;;
    --max-stories)
      [ "$#" -ge 2 ] || usage_error "--max-stories needs a number"
      [[ "$2" =~ ^[1-9][0-9]{0,5}$ ]] || usage_error "--max-stories must be a positive integer"
      max_stories="$2"; shift 2 ;;
    --drain-history) mode="history"; shift ;;
    --mint-batch-id) mode="mint"; shift ;;
    --check-batch-id)
      [ "$#" -ge 2 ] || usage_error "--check-batch-id needs the id to check"
      mode="checkid"; check_id="$2"; shift 2 ;;
    -h|--help)
      sed -n '/^# Usage:/,/^# Exit:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) usage_error "unknown argument: $(san "$1")" ;;
  esac
done
if [ "$mode" != check ] && [ -n "$target" ]; then
  usage_error "--to applies only to the eligibility check"
fi

type -P jq >/dev/null 2>&1 || stop "jq is not on PATH"

self="$(resolve_self "${BASH_SOURCE[0]}")" || stop "this script's own path could not be resolved"
[ "$self" -ef "${BASH_SOURCE[0]}" ] || stop "this script resolved to a file that is not the one executing"
harness_root="$(cd -P -- "$(dirname -- "$self")/.." 2>/dev/null && pwd -P)" || stop "the harness root could not be resolved"
resolver="$harness_root/scripts/governance-profile.sh"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "$harness_root/home/hooks/jq-neutral.sh" ] \
  || . "$harness_root/home/hooks/jq-neutral.sh"
# "Installed" is the neutral jq RUNNING, after the source (AB#1054).
{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || stop "jq on PATH does not run with HOME=/dev/null"
adopt="$harness_root/scripts/verify-requirement-adoption.sh"
forge_loader="$harness_root/scripts/forge/load-config.sh"
for f in "$resolver" "$adopt" "$forge_loader"; do
  [ -f "$f" ] || stop "a harness component is missing: $(san "$f")"
done

# Every diagnostic below states its fixed reason FIRST and an untrusted,
# variable-length value (a path, a key, a platform name) LAST: san() cuts a long
# value at 120 characters, and a long path in front would cut the reason off.
[ -d "$repo" ] || stop "--repo is not a directory: '$(san "$repo")'"
top="$(cd -P -- "$repo" 2>/dev/null && pwd -P)" || stop "--repo could not be entered: '$(san "$repo")'"
if command -v git >/dev/null 2>&1 && t="$(git -C "$top" rev-parse --show-toplevel 2>/dev/null </dev/null)" && [ -n "$t" ]; then
  top="$t"
fi

# -----------------------------------------------------------------------------
# The board context: Story type, platform and component slug, read through the
# port's OWN config and process loaders (in a subshell, in the repo) so this
# script asks the board for exactly what the port would.
# Sets B_CONFIGURED (0|1), B_WIT, B_PLATFORM, B_MOCK (0|1), B_SLUG, B_SOURCE;
# B_ERROR on failure.
# -----------------------------------------------------------------------------
B_CONFIGURED=0 B_WIT="" B_PLATFORM="" B_MOCK=0 B_SLUG="" B_SOURCE="" B_ERROR=""

repo_key_name() {
  local url name
  url="$(git -C "$top" remote get-url origin 2>/dev/null </dev/null)" || url=""
  # A fragment, then a query string, never reach the name (`?token=...`).
  url="${url%%#*}"; url="${url%%\?*}"
  url="${url%/}"
  if [ -n "$url" ]; then
    # The last path segment only — never the host or any userinfo in front of it.
    name="${url##*/}"; name="${name##*:}"; name="${name##*@}"; name="${name%.git}"
  else
    name="$(basename -- "$top")"
  fi
  printf '%s' "$name"
}

# slug_join <identity> <lossless-text> <part>... — the parts joined with '.',
# with `_<short_hash identity>` appended when the joined parts differ from
# <lossless-text> (the identity as it would read if folding lost nothing).
slug_join() {
  local identity="$1" want="$2" s="" p h
  shift 2
  for p in "$@"; do s="${s:+$s.}${p:-x}"; done
  if [ "$s" != "$want" ]; then
    h="$(short_hash "$identity")" || return 1
    s="${s}_$h"
  fi
  printf '%s' "$s"
}

board_context() {
  local cfg boards_dir f fields=() comp comp_id owner repo name
  cfg="${BOARD_CONFIG:-$top/board.env}"
  if [ -f "$cfg" ]; then
    B_CONFIGURED=1
    if ! boards_dir="$(cd -P -- "$(dirname -- "$board")" 2>/dev/null && pwd -P)"; then
      B_ERROR="the board port's directory could not be entered"; return 1
    fi
    # NUL-separated: a value from board.env may hold any byte but NUL.
    # shellcheck disable=SC2016  # the inner script expands its OWN variables
    while IFS= read -r -d '' f; do fields+=("$f"); done < <(
      cd "$top" && bash -c '
        . "$1/load-config.sh" >/dev/null 2>&1 || exit 0
        . "$1/load-process.sh" >/dev/null 2>&1 || exit 0
        printf "%s\0" "${WIT_STORY:-}" "${BOARD_PLATFORM:-}" "${AZDO_COMPONENT:-}" "${AZDO_COMPONENT_ID:-}" \
          "${GITHUB_OWNER:-}" "${GITHUB_REPO:-}" OK' \
        _ "$boards_dir" </dev/null 2>/dev/null)
    if [ "${#fields[@]}" -ne 7 ] || [ "${fields[6]}" != OK ] || [ -z "${fields[0]}" ]; then
      B_ERROR="the board's configuration or process profile could not be loaded through the port's loaders"; return 1
    fi
    B_WIT="${fields[0]}" B_PLATFORM="${fields[1]}"
    comp="${fields[2]}" comp_id="${fields[3]}" owner="${fields[4]}" repo="${fields[5]}"
    # The same grammar the forge criterion holds a platform to. `Mock`, `./mock`
    # or `../boards/mock` would make the port source mock.sh (a case-insensitive
    # filesystem, a path) while comparing unequal to "mock".
    if ! [[ "$B_PLATFORM" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
      B_ERROR="board.env names a BOARD_PLATFORM that is not an adapter name ([a-z0-9][a-z0-9_-]*): '$(san "$B_PLATFORM")'"; return 1
    fi
    # The mock by name, or by FILE: an alias of mock.sh is the mock too.
    if [ "$B_PLATFORM" = mock ] || [ "$boards_dir/$B_PLATFORM.sh" -ef "$boards_dir/mock.sh" ]; then B_MOCK=1; fi
    case "$B_PLATFORM" in
      azuredevops)
        [[ "$comp_id" =~ ^[0-9]{1,12}$ ]] \
          || { B_ERROR="AZDO_COMPONENT_ID is not a work-item id (digits); the component has no identity to build a batch-id slug from"; return 1; }
        name="$(slug_fold "$comp" 32)"
        B_SLUG="${name:-component}-$comp_id"
        B_SOURCE="AZDO_COMPONENT_ID ($comp_id), labelled by AZDO_COMPONENT" ;;
      github)
        owner="$(lower "$owner")" repo="$(lower "$repo")"
        B_SLUG="$(slug_join "$owner/$repo" "$owner.$repo" "$(slug_fold "$owner" 20)" "$(slug_fold "$repo" 24)")" \
          || { B_ERROR="no sha256 tool (sha256sum or shasum) to build a batch-id slug with"; return 1; }
        B_SOURCE="GITHUB_OWNER/GITHUB_REPO" ;;
    esac
  fi
  if [ -z "$B_SOURCE" ]; then
    name="$(repo_key_name)"
    B_SLUG="$(slug_join "$name" "$name" "$(slug_fold "$name" 40)")" \
      || { B_ERROR="no sha256 tool (sha256sum or shasum) to build a batch-id slug with"; return 1; }
    B_SOURCE="repository name"
  fi
  # Belt and braces: whatever the branch, the slug is in the reader's grammar.
  if ! [[ "$B_SLUG" =~ ^[a-z0-9][a-z0-9._-]{0,63}$ ]]; then
    B_ERROR="internal: the component ($B_SOURCE) produced no usable batch-id slug"; return 1
  fi
  return 0
}

if [ "$mode" = mint ]; then
  board_context || stop "$B_ERROR - no batch id minted (an id under the wrong component would split this repo's history)"
  printf 'drain-%s-%s\n' "$(date -u +%Y%m%dT%H%M%SZ)" "$B_SLUG"
  exit 0
fi

# --check-batch-id: the one validator a BATCH_ID passes before ANY use. The id
# may have come back from a resume note, a plan file — anything a resuming
# session reads — so it is checked as untrusted text: a strict grammar (a real
# calendar-shaped UTC stamp), this repo's slug EXACTLY, and not future-dated.
if [ "$mode" = checkid ]; then
  board_context || stop "$B_ERROR - the batch id cannot be checked against this repo's component"
  limit="$(jq -nr --argjson s "$FUTURE_SKEW_SECONDS" 'now + $s | strftime("%Y%m%dT%H%M%SZ")')" \
    || stop "the current time could not be computed"
  id_re='^drain-([0-9]{4}(0[1-9]|1[0-2])(0[1-9]|[12][0-9]|3[01])T([01][0-9]|2[0-3])[0-5][0-9][0-5][0-9]Z)-([a-z0-9._-]{1,64})$'
  problem=""
  if [ -z "$check_id" ]; then
    problem="the batch id is empty - never stamp without one"
  elif [ "${#check_id}" -gt 100 ] || ! [[ "$check_id" =~ $id_re ]]; then
    problem="the batch id is not of the form drain-<UTC yyyymmddThhmmssZ>-<component slug>"
  elif [ "${BASH_REMATCH[5]}" != "$B_SLUG" ]; then
    problem="the batch id names component \"${BASH_REMATCH[5]}\", not this repo's \"$B_SLUG\""
  elif [[ "${BASH_REMATCH[1]}" > "$limit" ]]; then
    problem="the batch id is dated in the future (${BASH_REMATCH[1]}, more than ${FUTURE_SKEW_SECONDS}s past now)"
  fi
  if [ -n "$problem" ]; then
    say "INVALID batch id: $problem"
    exit 3
  fi
  say "batch id valid for component \"$B_SLUG\""
  exit 0
fi

# -----------------------------------------------------------------------------
# Criteria. Each sets C_BODY: one JSON object {id, status, evidence, observed},
# status pass|fail|unknown.
# -----------------------------------------------------------------------------
C_BODY=""

body() {  # <id> <status> <evidence> [observed-json]
  C_BODY="$(jq -nc --arg id "$1" --arg s "$2" --arg e "$3" --argjson o "${4:-"{}"}" \
    '{id: $id, status: $s, evidence: $e, observed: $o}')"
}

crit_requirements_adopted() {
  local out rc=0
  out="$(bash "$adopt" --repo "$top" --quiet 2>/dev/null </dev/null)" || rc=$?
  case "$rc" in 0|3) ;; *)
    body requirements-adopted unknown "the adoption checker could not answer (exit $rc)" "{\"exit\":$rc}"; return ;;
  esac
  C_BODY="$(jq -c '
    if (.adopted | type) == "boolean" then
      { id: "requirements-adopted",
        status: (if .adopted then "pass" else "fail" end),
        evidence: (if .adopted then "\(.declared_requirement_count) requirement(s) declared, all named by tests"
                   else "not adopted: manifest_present=\(.manifest_present), unmapped=\(.unmapped_requirements | length), undeclared=\(.undeclared_requirements | length)"
                        + (if (.missing | length) > 0 then "; " + (.missing | join("; ")) else "" end) end),
        observed: {adopted, manifest_present, declared_requirement_count, annotated_requirement_count,
                   unmapped: (.unmapped_requirements | length), undeclared: (.undeclared_requirements | length), missing} }
    else error("no adopted field") end' <<<"$out" 2>/dev/null)" \
    || body requirements-adopted unknown "the adoption checker's report is unreadable"
}

crit_forge_and_queue() {
  local res platform="" problems='' gate="$top/scripts/queue-gate.json" note='' cfg first
  if [ ! -f "$top/forge.env" ]; then
    problems="no forge.env at the repository root"
  else
    # The harness's parser reads forge.env as DATA. A clean environment, so the
    # operator's own FORGE_* variables cannot stand in for the repo's file.
    # shellcheck disable=SC2016  # the inner script expands its OWN $1, by design
    res="$(env -i PATH="$PATH" HOME="${HOME:-}" FORGE_CONFIG="$top/forge.env" \
      bash -c '. "$1" 2>&1 >/dev/null || { echo; echo "LOADFAIL"; exit 0; }; echo; printf "OK %s" "${FORGE_PLATFORM:-}"' _ "$forge_loader" 2>&1 </dev/null)" || true
    case "$(printf '%s\n' "$res" | tail -n1)" in
      "OK "*)
        platform="$(printf '%s\n' "$res" | tail -n1)"; platform="${platform#OK }"
        if ! [[ "$platform" =~ ^[a-z0-9][a-z0-9_-]*$ ]]; then
          problems="forge.env names an invalid platform"; platform=""
        else
          case "$platform" in
            port|lib|load-config|queue|jq-neutral) problems="forge.env names '$platform', which is not a platform" ;;
            *)
              if [ "$platform" = mock ] \
                 || [ "$harness_root/scripts/forge/$platform.sh" -ef "$harness_root/scripts/forge/mock.sh" ]; then
                # The mock is a FILE, not a spelling: an alias of mock.sh is the mock.
                if mock_allowed; then note="$MOCK_NOTE"
                else problems="forge.env names the mock forge, a test double - not a provisioned forge (FORGE_PLATFORM=$platform)"; fi
              elif [ ! -f "$harness_root/scripts/forge/$platform.sh" ]; then
                problems="forge.env names a platform for which the harness has no forge adapter: '$platform'"
              fi ;;
          esac
        fi ;;
      *)
        # The loader's first line names the file before its reason ("ERROR:
        # <path> line 2 sets unknown key 'K'."). Lift the path out so the reason
        # leads and the path, sanitized and bounded on its own, comes last.
        cfg="$top/forge.env"
        first="$(printf '%s\n' "$res" | grep -v '^$' | head -n1)" || first=""
        first="${first#ERROR: }"
        case "$first" in
          "$cfg "*) first="${first#"$cfg "}" ;;
          *": $cfg") first="${first%": $cfg"}" ;;
        esac
        problems="forge.env does not load: $(san "$first") (in $(san "$cfg"))" ;;
    esac
  fi
  # The queue must be a script, not a placeholder: non-empty, and it parses.
  # `bash -n` reads the file and executes nothing.
  if [ ! -f "$top/scripts/forge/queue.sh" ]; then
    problems="${problems:+$problems; }the integration queue (scripts/forge/queue.sh) is not shipped in the repo"
  elif [ ! -s "$top/scripts/forge/queue.sh" ]; then
    problems="${problems:+$problems; }the integration queue (scripts/forge/queue.sh) is empty"
  elif ! bash -n "$top/scripts/forge/queue.sh" </dev/null >/dev/null 2>&1; then
    problems="${problems:+$problems; }the integration queue (scripts/forge/queue.sh) does not parse (bash -n)"
  fi
  if [ ! -f "$gate" ]; then
    problems="${problems:+$problems; }no queue gate artifact (scripts/queue-gate.json)"
  elif [ "$(jq -rs "if length == 1 then (.[0] | if $JQ_QUEUE_GATE_OK then \"ok\" else \"bad\" end) else \"bad\" end" "$gate" 2>/dev/null </dev/null || echo bad)" != ok ]; then
    problems="${problems:+$problems; }scripts/queue-gate.json fails the queue's own acceptance predicate"
  fi
  if [ -z "$problems" ]; then
    body forge-and-queue-provisioned pass "queue and gate artifact present and valid; forge platform '$platform'$note" \
      "{\"forge_platform\":\"$platform\"}"
  else
    body forge-and-queue-provisioned fail "$problems$note" \
      "$(if [ -n "$platform" ]; then printf '{"forge_platform":"%s"}' "$platform"; else printf '{"forge_platform":null}'; fi)"
  fi
}

crit_clean_drains() {
  local need="$1" items total ids id comments rc calls=0 events='' out note='' seen dry
  if ! board_context; then
    if [ "$B_CONFIGURED" -eq 0 ]; then
      body clean-drains fail "no board is configured (board.env): drain history is recorded on the board, so a repo without one has none" '{"board":false}'
    else
      body clean-drains unknown "$B_ERROR" "$(jq -nc --arg p "$(san "$B_PLATFORM")" '{board_platform: $p}')"
    fi
    return
  fi
  if [ "$B_CONFIGURED" -eq 0 ]; then
    body clean-drains fail "no board is configured (board.env): drain history is recorded on the board, so a repo without one has none" '{"board":false}'
    return
  fi
  seen="$(jq -nc --arg p "$B_PLATFORM" --argjson m "$(if [ "$B_MOCK" -eq 1 ]; then echo true; else echo false; fi)" \
    '{board_platform: $p, board_is_mock: $m}')"
  if [ "$B_MOCK" -eq 1 ]; then
    if mock_allowed; then
      note="$MOCK_NOTE"
    else
      body clean-drains fail "the board is the mock adapter, a test double - its history is not drain history (BOARD_PLATFORM=$B_PLATFORM is mock.sh)" "$seen"
      return
    fi
  fi
  if [ ! -f "$board" ]; then
    body clean-drains unknown "the board port is missing: $(san "$board")" "$seen"; return
  fi
  # BOARD_DRY_RUN=1 for the mock ONLY (see READ-ONLY in the header): a live
  # adapter's list_items answers [] under it without reading the board.
  dry=""
  [ "$B_MOCK" -ne 1 ] || dry="BOARD_DRY_RUN=1"
  rc=0
  items="$(cd "$top" && env ${dry:+"$dry"} bash "$board" list_items "$B_WIT" 2>/dev/null </dev/null)" || rc=$?
  if [ "$rc" -ne 0 ] || ! ids="$(jq -rs '
        if length == 1 and (.[0] | type) == "array"
           and all(.[0][]; type == "object" and ((.id | tostring) | test("\\A[0-9]{1,12}\\z")))
        then .[0][].id | tostring else error("unreadable") end' <<<"$items" 2>/dev/null)"; then
    body clean-drains unknown "list_items through the board port failed or returned an unreadable answer (exit $rc)" "$seen"; return
  fi
  total=0
  while IFS= read -r id <&3; do [ -n "$id" ] && total=$((total + 1)); done 3<<<"$ids"
  if [ "$total" -gt "$max_stories" ]; then
    body clean-drains unknown \
      "the board holds $total Stories, more than the scan bound ($max_stories); raise --max-stories to read the whole history" \
      "$(jq -c --argjson n "$total" '. + {stories: $n}' <<<"$seen")"
    return
  fi
  if [ "$total" -eq 0 ]; then
    body clean-drains unknown \
      "board returned no Stories - indistinguishable from an unauthenticated or stubbed read" \
      "$(jq -c '. + {stories: 0}' <<<"$seen")"
    return
  fi
  # fd 3 carries the id list, and every child gets /dev/null on stdin: a port
  # that reads stdin must not be able to swallow the ids still to come.
  while IFS= read -r id <&3; do
    [ -n "$id" ] || continue
    calls=$((calls + 1))
    rc=0
    comments="$(cd "$top" && env ${dry:+"$dry"} bash "$board" get_comments "$id" 2>/dev/null </dev/null)" || rc=$?
    if [ "$rc" -eq 1 ]; then continue; fi   # gone since list_items: nothing to read
    if [ "$rc" -ne 0 ]; then
      body clean-drains unknown "get_comments $id through the board port failed (exit $rc) - the history cannot be read" "$seen"; return
    fi
    if ! out="$(jq -c -s --arg id "$id" "$JQ_STORY_MARKERS" <<<"$comments" 2>/dev/null)"; then
      body clean-drains unknown "the comments of $id could not be parsed" "$seen"; return
    fi
    [ -z "$out" ] || events="$events$out"$'\n'
  done 3<<<"$ids"
  if [ "$calls" -ne "$total" ]; then
    body clean-drains unknown "internal: read the comments of $calls of $total Stories" "$seen"; return
  fi
  # The accumulated events reach jq on STDIN, never in argv: a long board
  # history must not be able to overflow the argument list.
  C_BODY="$(printf '%s' "$events" | jq -c -s --arg slug "$B_SLUG" --arg source "$B_SOURCE" \
      --argjson need "$need" --argjson total "$total" --argjson skew "$FUTURE_SKEW_SECONDS" \
      --arg note "$note" --arg platform "$B_PLATFORM" "$JQ_HISTORY")" \
    || body clean-drains unknown "the batch history could not be summarized" "$seen"
}

if [ "$mode" = history ]; then
  need="$(printf '%s\n' "$PROMOTION_CRITERIA" | awk -F'|' '$2 == "clean-drains" { print $3; exit }')"
  [[ "$need" =~ ^[1-9][0-9]*$ ]] || stop "internal: clean-drains declares no streak length"
  crit_clean_drains "$need"
  printf '%s\n' "$C_BODY" | jq -a --argjson need "$need" '{id, parameter: $need, status, evidence, observed}'
  if jq -e '.status == "unknown"' <<<"$C_BODY" >/dev/null; then exit 65; fi
  exit 0
fi

# -----------------------------------------------------------------------------
# The posture — ONE resolver run, the vocabulary included.
# -----------------------------------------------------------------------------
# The resolver's stderr names the repo's paths and its gate.json's values, so it
# is relayed through say() — made inert — never passed straight to the terminal.
rc=0
resolver_err="$(mktemp "${TMPDIR:-/tmp}/governance-promotion.XXXXXX")" || stop "a temporary file could not be created"
trap 'rm -f "$resolver_err"' EXIT
posture="$(bash "$resolver" --repo "$top" --with-vocabulary 2>"$resolver_err" </dev/null)" || rc=$?
while IFS= read -r line || [ -n "$line" ]; do
  [ -z "$line" ] || say "$line"
done <"$resolver_err"
[ "$rc" -eq 0 ] || stop "the governance posture could not be resolved (resolver exit $rc)"

US=$'\037'
parsed="$(jq -r --arg to "$target" '
  (if .gated then (.rung | ltrimstr("R") | tonumber) else 0 end) as $n
  | .vocabulary.profiles as $ps
  | (if $to == "" then ([$ps[] | select((.rung | ltrimstr("R") | tonumber) == $n + 1)] | .[0])
     else ([$ps[] | select(.name == $to)] | .[0]) end) as $t
  | [ .profile,
      (if .gated then .rung + " (" + .profile + ")" else "R0 (ungated)" end),
      ($t.name // ""), ($t.rung // ""),
      (if $to == "" then "" elif $t == null then "unknown"
       elif ($t.rung | ltrimstr("R") | tonumber) <= $n then "not-above" else "" end),
      ([$ps[].name] | join(" ")) ]
  | join("\u001f")' <<<"$posture" 2>/dev/null)" || stop "the resolved posture is unreadable"
IFS="$US" read -r cur_profile cur_label target target_rung to_problem profile_names <<<"$parsed"
[ -n "$cur_profile" ] || stop "the resolved posture names no profile"
case "${to_problem:-}" in
  unknown)   usage_error "--to is not a declared profile ($profile_names)" ;;
  not-above) usage_error "--to '$target' is not above the current rung $cur_label - that would not be a promotion" ;;
esac

# -----------------------------------------------------------------------------
# Evaluate. The criteria table is read on fd 3 and every criterion's children
# get /dev/null on stdin, so nothing a criterion runs can eat the rows after it.
# -----------------------------------------------------------------------------
results=''
declared=0
answered=0
if [ -n "$target" ]; then
  while IFS='|' read -r c_target c_id c_param _ <&3; do
    [ "$c_target" = "$target" ] || continue
    declared=$((declared + 1))
    C_BODY=""
    case "$c_id" in
      requirements-adopted)        crit_requirements_adopted ;;
      forge-and-queue-provisioned) crit_forge_and_queue ;;
      clean-drains)                crit_clean_drains "$c_param" ;;
      coverage-gate)
        C_BODY="$(jq -c '{ id: "coverage-gate",
                           status: (if .dials.coverage.value == "gate" then "pass" else "fail" end),
                           evidence: (if .dials.coverage.value == "gate" then "dials.coverage resolves to gate"
                                      else "dials.coverage resolves to \"\(.dials.coverage.value)\", not gate" end),
                           observed: {coverage: .dials.coverage.value, source: .dials.coverage.source} }' <<<"$posture")" \
          || stop "internal: coverage-gate could not be read from the posture" ;;
      *) stop "internal: criterion '$c_id' has no implementation" ;;
    esac
    [ -n "$C_BODY" ] || stop "internal: criterion '$c_id' produced no answer"
    results="$results$C_BODY"$'\n'
    answered=$((answered + 1))
  done 3<<<"$PROMOTION_CRITERIA"
  [ "$answered" -eq "$declared" ] || stop "internal: $answered of $declared declared criteria were answered"
fi

# -----------------------------------------------------------------------------
# The report: posture first, then each criterion's answer, all on stdin.
# -----------------------------------------------------------------------------
# shellcheck disable=SC2016
JQ_REPORT='
  .[0] as $posture | .[1:] as $answers
  | ($table | split("\n") | map(select(length > 0) | split("|"))
     | map({key: .[1], value: {target: .[0], parameter: .[2], question: .[3]}}) | from_entries) as $rows
  | [ $answers[] | . as $a | $rows[$a.id] as $row
      | { id: $a.id,
          parameter: (if ($row.parameter // "") == "" then null else ($row.parameter | tonumber) end),
          question: $row.question, status: $a.status, evidence: $a.evidence, observed: $a.observed } ] as $criteria
  | (if $target == "" then "at-top"
     elif ($criteria | length) == 0 then "no-criteria"
     elif any($criteria[]; .status == "fail") then "not-eligible"
     elif any($criteria[]; .status != "pass") then "undetermined"
     else "eligible" end) as $verdict
  | (if $verdict != "eligible" then null else
       # Overrides that would read as DEVIATIONS once the profile is raised: the
       # proposal names them so the reviewer decides about each one, rather than
       # the promotion silently carrying a lower dial along.
       ([$posture.vocabulary.profiles[] | select(.name == $target) | .dials] | .[0]) as $want
       | [ $posture.dials | to_entries[] | select(.value.source == "override")
           | .key as $d | .value.value as $have
           | ([$posture.vocabulary.dials[] | select(.name == $d) | .values] | .[0]) as $vals
           | select(($vals | index($have)) > ($vals | index($want[$d])))
           | {dial: $d, value: $have, profile_value: $want[$d]} ] as $carried
       | { type: "Story",
           title: "Promote \($repo_name) governance from \($cur_label) to \($target_rung) (\($target))",
           change: { file: ".claude/gate.json", set: { governance: $target } },
           overrides_that_become_deviations: $carried,
           evidence: [ $criteria[] | {criterion: .id, evidence} ],
           acceptance: [
             ".claude/gate.json declares \"governance\": \"\($target)\" and the resolver reports rung \($target_rung)",
             "every promotion criterion still passes at merge time (re-run governance-promotion.sh --to \($target))",
             "each override listed in overrides_that_become_deviations is removed or explicitly justified in the PR" ],
           how: "create this item through /refine; it is delivered by the drain like any other change. Editing gate.json outside a tracked work item is drift." }
     end) as $proposal
  | { repo: $repo, harness_root: $harness_root,
      current: {profile: $posture.profile, rung: $cur_label},
      target: (if $target == "" then null else {profile: $target, rung: $target_rung} end),
      verdict: $verdict, eligible: ($verdict == "eligible"),
      criteria: $criteria, proposed_work_item: $proposal,
      created: false,
      test_only_mock_override: $mock_override }'

report="$( { printf '%s\n' "$posture"; printf '%s' "$results"; } | jq -a -s \
  --arg repo "$top" --arg repo_name "$(basename -- "$top")" --arg harness_root "$harness_root" \
  --arg cur_label "$cur_label" --arg target "$target" --arg target_rung "$target_rung" \
  --arg table "$PROMOTION_CRITERIA" \
  --argjson mock_override "$(if mock_allowed; then echo true; else echo false; fi)" \
  "$JQ_REPORT")" || stop "internal: the report could not be assembled"
printf '%s\n' "$report"

# --- the human view -------------------------------------------------------------
# First line: the verdict word, then the table. Every line goes through say();
# the proposal is printed from the report itself, as ASCII JSON (`jq -a`).
# flat() maps C0 and DEL, by codepoint, to a space. Not a regex: Oniguruma (jq
# 1.6 and 1.7) misreads `[\u0000-\u001f\u007f]` as roughly [0-u] and blanked the
# text itself, and `[[:cntrl:]]` also takes C1. Bytes >= 0x80 are say()'s job.
human="$(jq -r 'def flat: [explode[] | if . < 32 or . == 127 then 32 else . end] | implode;
  .verdict,
  "\(.repo | flat): \(.current.rung) -> \(if .target == null then "(no higher rung)" else "\(.target.rung) (\(.target.profile))" end)",
  (if (.criteria | length) > 0 then
     "| criterion | status | evidence |", "| --- | --- | --- |",
     (.criteria[] | "| \(.id)\(if .parameter then " (\(.parameter))" else "" end) | \(.status | ascii_upcase) | \(.evidence | flat | gsub("\\|"; "/")) |")
   else empty end)' <<<"$report")" \
  || stop "internal: the report could not be rendered"
verdict="${human%%$'\n'*}"
rest="${human#*$'\n'}"
while IFS= read -r line; do
  [ -z "$line" ] || say "$line"
done <<<"$rest"

case "$verdict" in
  eligible)
    say "verdict: ELIGIBLE. Proposed work item (printed, NOT created - create it through /refine; gate.json is not edited here):"
    while IFS= read -r line; do say "  $line"; done < <(jq -a '.proposed_work_item' <<<"$report")
    exit 0 ;;
  not-eligible)
    say "verdict: NOT ELIGIBLE - every criterion must pass, and at least one definitely failed; nothing is proposed."
    exit 3 ;;
  no-criteria)
    say "verdict: NOT ELIGIBLE - no promotion criteria are declared for '$(san "$target")', and an undeclared bar is never a passed one."
    exit 3 ;;
  at-top)
    say "verdict: NOT ELIGIBLE - $cur_label is the top rung."
    exit 3 ;;
  undetermined)
    say "verdict: UNDETERMINED - no criterion failed, but at least one could not be answered; that is never a pass."
    exit 65 ;;
esac
stop "internal: unhandled verdict '$(san "$verdict")'"
