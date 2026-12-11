#!/usr/bin/env bash
#
# check-scope.sh — does this item's actual change stay inside the file surface
# it declared?
#
# The declared surface is what bought the item its track (plan-tracks.sh). A
# change that reaches outside it invalidates that arithmetic AFTER the fact:
# the item may now be writing a file another in-flight track is writing too.
# So the surface is not a plan the drain forgets once work starts — it is
# CHECKED before the change is proposed, and a change outside it stops the
# item, and stops any in-flight track the excess intersects.
#
# ---------------------------------------------------------------------------
# WHY THIS REUSES THE GATE'S MATCHER
# ---------------------------------------------------------------------------
# `hook_path_matches` (home/hooks/lib.sh) is the same glob code the
# protected-path gate runs. A second matcher here would drift from it, and the
# direction it drifts is "fewer files look in-scope" or "more files look
# in-scope" — both wrong, one silently. The globs are passed as a QUOTED ARRAY
# EXPANSION (`"${globs[@]}"`): an unquoted one is word-split AND pathname-
# expanded by the shell, and `home/**` is by construction a pattern the shell
# is willing to expand, so the matcher would never see the glob at all. That
# call-site bug is documented in change-flow.md § Protected-path trigger; it is
# not repeated here.
#
# ---------------------------------------------------------------------------
# EVERY FAILURE IS LOUD
# ---------------------------------------------------------------------------
# The natural result of every failure mode below — a base that does not
# resolve, a matcher that did not load, a surface nobody declared — is "no
# excess found", which is the one wrong answer that looks like a right one.
# Each of them exits 65 instead.
#
# ---------------------------------------------------------------------------
# THE ONE ADMITTED EDIT OUTSIDE THE SURFACE (AB#985, REQ-636)
# ---------------------------------------------------------------------------
# A change that adds a requirement's first test MUST add that id to
# `.claude/requirements.json` in the same change, or the adoption check
# (scripts/verify-requirement-adoption.sh) refuses the repo for an undeclared
# requirement. A Story that forgot to declare the manifest therefore had two
# exits, both bad: stop on scope, or leave the manifest stale. Refinement is
# told to declare the manifest anyway (home/skills/refine/SKILL.md § 1); this is
# the backstop, and it is an ALLOWLIST of exactly one shape. The manifest, when
# outside the surface, is admitted only if:
#
#   * no other in-flight track's surface covers it (a file two tracks write is
#     that track's stop too, whatever this change does to it; see .intersects);
#   * the change MODIFIES it as a regular file (not created, deleted, retyped
#     or turned into a symlink);
#   * base and head are each at most _SCOPE_MAX_MANIFEST_BYTES, asked of git
#     before either is read, and each is UTF-8 text with no NUL or other
#     control byte but TAB, LF and CR, checked before any parser sees it;
#   * each side parses with jq's STRICT parser as exactly one JSON value (the
#     stream reader alone accepts some text no other reader does), nested at
#     most _SCOPE_MAX_MANIFEST_DEPTH deep and with key paths that weigh at
#     most _SCOPE_MAX_PATH_BYTES, all checked before the stream reader runs;
#   * each side is read ONCE, by one jq stream reading that must agree with
#     the strict parse, and that one reading
#     is what is counted, typed, scanned for duplicate keys and compared: it
#     is exactly one JSON object with no duplicate key at any depth (jq keeps
#     the LAST of two equal keys while a reviewer reads the first), and every
#     number or literal in it is spelt exactly as jq reads it, so equal values
#     mean equal text;
#   * the documents are equal apart from `.requirements`, and removing the
#     added entries from head's `.requirements` leaves base's array exactly,
#     in order — nothing removed, edited or reordered;
#   * every added entry is exactly `{"id": "REQ-N"}`, an id base does not
#     declare, added once; at least one and at most _SCOPE_MAX_ADDED_IDS;
#   * every added id is NAMED BY THIS CHANGE: a test file inside the declared
#     surface AND under the manifest's test roots (as the adoption check
#     validates them, defaults included) carries an annotation for it at head
#     that the same file did not carry at base. An id that only a pre-existing
#     test names is not "its own new test", and stays excess.
#
# Everything else about the manifest stays excess (exit 3), with the rule that
# refused it in `.not_admitted`. The manifest and the test files are written by
# the change being judged, so they are read as DATA only: blobs by object id,
# parsed by jq or matched by grep, never evaluated, sourced or glob-expanded.
# A git step that fails here is "cannot compare" (exit 65), never "admitted".
#
# What counts as an annotation, which files can carry one and where they may
# live, is the adoption check's vocabulary, COPIED here (this script must stay self-contained beside
# plan-tracks.sh). A test asserts the copies are identical; see
# _SCOPE_ANNOTATION. The admission proves the id is NAMED by a new test, not
# that the test is honest or passes — that is the adoption check's and the
# verify run's question, not scope's.
#
# ---------------------------------------------------------------------------
# I/O
# ---------------------------------------------------------------------------
#   check-scope.sh --worktree DIR --base REF
#                  [--glob G]... [--surface-file F]
#                  [--conflict-map M] [--item ID] [--quiet]
#
# The surface comes from the conflict map's entry for --item, OR from
# --glob/--surface-file — never both: the map is the record of what was
# approved, and a glob that could quietly replace it is a second, unrecorded
# plan. Passing the map additionally answers the second half of the question:
# WHICH other tracks an excess intersects.
#
# stdout: the finding, as JSON — including the `surface` judged against,
# its `surface_source` and the `matcher` that judged it, so the verdict stays
# checkable after the run; `admitted` lists an out-of-surface manifest edit
# that was admitted and the ids it added, `not_admitted` the rule that refused
# one. stderr: the operator-facing summary.
#
# Exit codes:
#   0   every changed file is inside the declared surface, or is the one
#       admitted shape of requirements-manifest edit (see THE ONE ADMITTED
#       EDIT OUTSIDE THE SURFACE below), recorded in `.admitted`
#   3   EXCESS — files outside the declared surface, named on stderr and in
#       `.excess`; any track they intersect is named in `.intersects`
#   64  usage error
#   65  cannot compare (fail closed — never reported as "clean")

if [ -z "${BASH_VERSION:-}" ]; then
  echo "check-scope.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

_SCOPE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# Every jq here runs without the user's ~/.jq (AB#1054): see home/hooks/jq-neutral.sh.
# shellcheck source=/dev/null
[ ! -f "${_SCOPE_DIR}/../../home/hooks/jq-neutral.sh" ] \
  || . "${_SCOPE_DIR}/../../home/hooks/jq-neutral.sh"

# The matcher loader, the glob primitives and the untrusted-glob validation all
# live in plan-tracks.sh, which is sourceable: one copy, one behaviour.
# shellcheck source=/dev/null
. "${_SCOPE_DIR}/plan-tracks.sh"

_scope_quiet=0

_scope_announce() {
  [ "$_scope_quiet" -eq 1 ] && return 0
  echo "  drain[scope]: $*" >&2
  return 0
}

_scope_usage() {
  echo "usage: check-scope.sh --worktree DIR --base REF" >&2
  echo "       [--glob G]... [--surface-file F] [--conflict-map M] [--item ID] [--quiet]" >&2
  exit 64
}

_scope_stop() {
  echo "  drain[scope]: CANNOT COMPARE — $1" >&2
  echo "  drain[scope]: this is NOT 'no excess found' — the item stops here" >&2
  exit 65
}

# =============================================================================
# the requirements-manifest admission (AB#985) — see the header
# =============================================================================

_SCOPE_MANIFEST_REL='.claude/requirements.json'

# COPIED, byte for byte, from scripts/verify-requirement-adoption.sh
# (_ADOPT_ANNOTATION and _ADOPT_EXCLUDED_EXTS): what a test says to name the
# requirement it verifies, and the data/doc extensions that are never a test.
# tests/requirements/ab-985-requirements-manifest-scope.bats fails when either
# copy drifts from its source; change both in one commit.
_SCOPE_ANNOTATION='^[[:space:]]*(#+|/{2,}|/\*+|\*+|-{2,}|;+)[[:space:]]*@verifies[[:space:]]+REQ-[0-9]+|^[[:space:]]*@test[[:space:]]+["'"'"']REQ-[0-9]+:|^[[:space:]]*(it|test|describe|specify)[[:space:]]*\([[:space:]]*["'"'"']REQ-[0-9]+:'
_SCOPE_EXCLUDED_EXTS='json yaml yml md txt csv'

# Ids are shaped AND length-bounded, as in the adoption check. An id longer
# than the bound names nothing (it is not cut down to a prefix that might
# match a declared id).
_SCOPE_ID_RE='^REQ-[0-9]{1,18}$'
_SCOPE_ID_JQ='\AREQ-[0-9]{1,18}\z'
_SCOPE_OID_RE='^[0-9a-f]{40}([0-9a-f]{24})?$'

# COPIED from scripts/verify-requirement-adoption.sh (_ADOPT_DEFAULT_ROOTS and
# _ADOPT_MAX_ROOTS): where the adoption scan looks for tests when the manifest
# declares no `test_roots`, and how many declared roots it accepts. A naming
# test counts only under these roots, because only there does the adoption
# check see it. The same drift test covers these copies.
_SCOPE_DEFAULT_ROOTS='tests
test
spec'
_SCOPE_MAX_ROOTS=64

# Bounds, checked BEFORE the manifest is parsed (bytes), before it is read
# event by event (depth) and before any test is read (ids). Past any of them,
# the manifest is not admitted and stays excess: the admission is a backstop
# for a Story that adds a few requirements, not a path for bulk manifest
# rewrites. jq's --stream reader has no depth limit of its own and every event
# it yields carries its FULL key path, which the reading then sorts, compares
# and writes out once per value: its cost is not the size of the text but the
# size of all those paths. So two more bounds hold the paths, both checked on
# the strict parse before a single stream event is read:
#   * depth: no value lies more than _SCOPE_MAX_MANIFEST_DEPTH keys or indices
#     deep (the real manifest's deepest is 3);
#   * path weight: summed over every scalar or empty container, its key path
#     counts each key's UTF-8 bytes plus one, and each index as one; the total
#     is at most _SCOPE_MAX_PATH_BYTES (the real manifest's is about 1 KB).
#     Without it, one long key above many values is copied into every one of
#     their paths: 1 MiB of text becomes gigabytes of paths.
# Inside these bounds every step below is linear in the bytes it reads, or
# n log n where it sorts.
_SCOPE_MAX_MANIFEST_BYTES=1048576
_SCOPE_MAX_MANIFEST_DEPTH=16
_SCOPE_MAX_PATH_BYTES=4194304
_SCOPE_MAX_ADDED_IDS=100

_scope_refusal_code=""
_scope_refusal_reason=""

_scope_refuse() {  # <code> <reason>
  _scope_refusal_code="$1"
  _scope_refusal_reason="$2"
  return 1
}

# _scope_is_test_file <path> — the adoption scan's test-file contract, applied
# to a path STRING: not under a `.git` or `.claude` directory, a basename the
# scan's `find -name` list accepts, and a final extension (case-insensitive)
# that is not a data/doc one. `case` matches the string; nothing here is
# expanded against the filesystem.
_scope_is_test_file() {
  local p="$1" base ext x
  case "/$p" in */.git/*|*/.claude/*) return 1 ;; esac
  base="${p##*/}"
  case "$base" in
    *.bats|*_test.*|*.test.*|test_*|*_spec.*|*.spec.*|*Test.*|*Tests.*|*Spec.*) ;;
    *) return 1 ;;
  esac
  ext=""
  case "$base" in *.*) ext="$(printf '%s' "${base##*.}" | tr '[:upper:]' '[:lower:]')" ;; esac
  for x in $_SCOPE_EXCLUDED_EXTS; do
    [ "$ext" != "$x" ] || return 1
  done
  return 0
}

# _scope_ids_in_blob <object-id> <out> — the ids the blob's annotations name,
# one per line, sorted and unique. The blob is read by object id, so no path
# from the change is ever interpreted. A binary blob names nothing (grep -I).
# Non-zero only when the blob could not be read or a grep failed outright
# (status >= 2); the caller turns that into "cannot compare".
_scope_ids_in_blob() {
  local rc=0
  git -C "$_scope_ws" cat-file blob "$1" >"$_scope_tmp/blob" 2>/dev/null || return 1
  grep -IoE -- "$_SCOPE_ANNOTATION" "$_scope_tmp/blob" >"$_scope_tmp/ann" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ] || return 1
  rc=0
  grep -oE -- 'REQ-[0-9]+' "$_scope_tmp/ann" >"$_scope_tmp/ann.req" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ] || return 1
  rc=0
  grep -E -- "$_SCOPE_ID_RE" "$_scope_tmp/ann.req" >"$_scope_tmp/ann.ids" 2>/dev/null || rc=$?
  [ "$rc" -le 1 ] || return 1
  LC_ALL=C sort -u "$_scope_tmp/ann.ids" >"$2" 2>/dev/null || return 1
}

# _scope_plain_text <file> <side> — the blob is UTF-8 text with no NUL and no
# other C0 control byte but TAB, LF and CR; checked BEFORE any jq call.
# jq 1.6's main-input reader drops the rest of a line after a NUL while
# --slurpfile and --rawfile read past it, and it turns invalid UTF-8 into
# U+FFFD; either way two readers of one blob would see two documents. So
# such a blob is never parsed at all. `od` turns every byte into a number and
# the awk below is a strict UTF-8 decoder (no overlong forms, no surrogates,
# nothing past U+10FFFF); it exits 3 for a control byte, 4 for bad UTF-8.
# shellcheck disable=SC2016  # awk source, not shell expansions
_SCOPE_BYTES_AWK='
{
  for (i = 1; i <= NF; i++) {
    b = $i + 0
    if (need > 0) {
      if (b < lo || b > hi) { bad = 4; exit }
      lo = 128; hi = 191; need--
      continue
    }
    if (b < 32) {
      if (b == 9 || b == 10 || b == 13) continue
      bad = 3; exit
    }
    if (b < 128) continue
    if (b >= 194 && b <= 223) { need = 1; lo = 128; hi = 191 }
    else if (b == 224) { need = 2; lo = 160; hi = 191 }
    else if (b >= 225 && b <= 236) { need = 2; lo = 128; hi = 191 }
    else if (b == 237) { need = 2; lo = 128; hi = 159 }
    else if (b == 238 || b == 239) { need = 2; lo = 128; hi = 191 }
    else if (b == 240) { need = 3; lo = 144; hi = 191 }
    else if (b >= 241 && b <= 243) { need = 3; lo = 128; hi = 191 }
    else if (b == 244) { need = 3; lo = 128; hi = 143 }
    else { bad = 4; exit }
  }
}
END { if (!bad && need > 0) bad = 4; exit bad + 0 }'

_scope_plain_text() {
  local f="$1" side="$2" rc=0
  LC_ALL=C od -An -v -tu1 "$f" | LC_ALL=C awk "$_SCOPE_BYTES_AWK" || rc=$?
  case "$rc" in
    0) return 0 ;;
    3) _scope_refuse unsafe-bytes "its ${side} content holds a NUL or another control byte"; return 1 ;;
    4) _scope_refuse unsafe-bytes "its ${side} content is not valid UTF-8"; return 1 ;;
    *) _scope_stop "the ${side} content of ${_SCOPE_MANIFEST_REL} could not be checked byte by byte" ;;
  esac
}

# _SCOPE_READ_JQ — ONE reading of one side, from which every judgement about
# that side is taken: run as `jq -n --stream --rawfile text F <prog> F`, it
# turns jq's --stream events into the value count, the type, the duplicate-key
# scan and the normalised document the comparison reads. Nothing re-parses the
# blob another way afterwards.
#
#   * STRICT FIRST. jq's stream reader is laxer than its normal parser, which
#     is what the adoption check (`jq empty`) and every other reader use: it
#     accepts a chained key (`{"a":"b":1}`, the first string dropped) on jq 1.6
#     and 1.7.1, and on 1.6 a container where a key belongs (`{"a":1,{"b":2}}`,
#     `{[]}`), and 1.6 aborts on some other malformed input. So before a single
#     stream event is read, the raw text must parse with jq's normal parser
#     (`fromjson`, which strips one leading byte-order mark exactly as the main
#     input reader does, and refuses a second, trailing data and a second
#     value) as exactly one value; anything else is not-one-object. The strict
#     parser refuses nesting past 256 levels (on these builds) and the parsed
#     value is then held to $max_depth by a walk that visits each value once
#     and stops after $max_depth levels; either is too-deep. Its key paths are
#     then weighed (`weight`, one visit per value, at most $max_depth calls
#     deep); over $max_path_bytes is too-large. Only then is `inputs` read, so
#     the stream reader never runs on an unbounded depth or path weight.
#   * The two readings must AGREE: the stream's leaf events must equal, in
#     order, the strict value's leaves, so what is compared below is the value
#     every strict reader sees. A disagreement is not-one-object.
#   * Duplicates: each key occurrence yields exactly one event — its scalar
#     leaf, or the close event of its container (whose path is the container's
#     last child, so the key's path is that minus one step). Array indices
#     never repeat, so only a repeated object key is reported.
#   * The document is its LEAF events (path, scalar-or-empty-container); with
#     no duplicate key they determine the value exactly, and sorted they ignore
#     key order. `top` holds the leaves outside `.requirements`; `req` each
#     requirements entry as its own sorted leaves, in array order (null when
#     `.requirements` is not an array).
#   * Literals are EXACT. jq reads a number as a double (so 100000000000000000001
#     and ...002 compare equal) and is lax about spelling (01, 1., +1, NaN). The
#     raw text, read once more as a string, is cut into its literal tokens
#     outside strings, and that list must equal, in order, the stream's
#     non-string scalars as jq would print them (a number through `+ 0`, which
#     forces a double on every jq version). Each number is therefore written as
#     the one canonical spelling of its value, and equal values mean equal text.
#     The cut is split-based, not regex-based: jq 1.6's global regex match is
#     quadratic. A \u escape for a surrogate is refused too: jq reads a lone low
#     surrogate as U+FFFD, so two different escapes would compare equal.
#   * `roots` is this side's `test_roots` as the adoption check validates it:
#     its defaults when absent; otherwise a non-empty array of at most
#     $max_roots printable-ASCII, relative paths without `..`, none containing
#     the manifest and none equal to or nested in another. Each is normalised
#     (empty and `.` segments dropped), as the adoption check's `cd -P` would.
#     Any other value is `roots_error`, and no root is guessed at.
# shellcheck disable=SC2016  # jq source, not shell expansions
_SCOPE_READ_JQ='
def refuse($c; $r): {code: $c, reason: $r};
def cat: add // "";
def sep($s): [.[] | ., $s] | cat;
def roots($leaves):
  [$leaves[] | select(.[0][0] == "test_roots")] as $t
  | if ($t | length) == 0 then {roots: ($default_roots | split("\n") | map(select(length > 0)))}
    elif any($t[]; (.[0] | length) != 2 or (.[0][1] | type) != "number" or (.[1] | type) != "string")
      then {roots_error: "test_roots is not a non-empty array of paths"}
    elif ($t | length) > $max_roots
      then {roots_error: "test_roots declares more than \($max_roots) roots"}
    else [$t[] | .[1]] as $raw
      | if any($raw[]; length == 0 or (explode | any(.[]; . < 32 or . > 126)))
          then {roots_error: "a test root is empty or not printable ASCII"}
        elif any($raw[]; startswith("/"))
          then {roots_error: "a test root is absolute"}
        else [$raw[] | split("/") | map(select(. != "" and . != "."))] as $segs
          | if any($segs[]; any(.[]; . == ".."))
              then {roots_error: "a test root escapes with .."}
            else [$segs[] | [.[] | ., "/"] | .[:-1] | cat] as $norm
              | if any($norm[]; . == "" or . == ".claude")
                  then {roots_error: "a test root contains the manifest"}
                elif any(range(0; $norm | length) as $i | range(0; $norm | length) as $j
                         | select($i != $j)
                         | $norm[$i] == $norm[$j] or ($norm[$i] | startswith($norm[$j] + "/")); .)
                  then {roots_error: "a test root is declared twice or nested in another"}
                else {roots: $norm} end
            end
        end
    end;
def too_deep($max):
  reduce range(0; $max) as $_ ([.]; [.[] | .[]?])
  | any(.[]; (type == "array" or type == "object") and length > 0);
def weight:
  if (type == "array" or type == "object") and length > 0
  then . as $v
    | reduce keys_unsorted[] as $k ([0, 0];
        ($v[$k] | weight) as $c
        | [.[0] + $c[0],
           .[1] + $c[1] + $c[0] * (if ($k | type) == "string" then ($k | utf8bytelength) + 1 else 1 end)])
  else [1, 0] end;
def leaves: path(..) as $p | getpath($p)
  | select((type != "array" and type != "object") or length == 0) | [$p, .];
(try ($text | fromjson | [.])
 catch (if type == "string" and startswith("Exceeds depth limit for parsing") then "deep" else "bad" end)
) as $strict
| if $strict == "bad"
    then refuse("not-one-object"; "is not exactly one JSON value to the strict JSON parser")
  elif $strict == "deep" or ($strict[0] | too_deep($max_depth))
    then refuse("too-deep"; "nests a value more than \($max_depth) keys or indices deep")
  elif ($strict[0] | weight | .[1]) > $max_path_bytes
    then refuse("too-large"; "spells out more than \($max_path_bytes) bytes of key paths, counted once per value")
  else
[inputs] as $ev
| ([$ev[] | select((length == 2 and (.[0] | length) == 0)
                   or (length == 1 and (.[0] | length) == 1))] | length) as $n
| if $n != 1 then refuse("not-one-object"; "holds \($n) JSON values, not one")
  elif ($ev[0] | if (.[0] | length) == 0 then .[1] != {} else (.[0][0] | type) != "string" end)
    then refuse("not-one-object"; "is not a JSON object")
  elif ([$ev[] | if length == 2 then .[0] elif (.[0] | length) >= 2 then .[0][:-1] else empty end]
        | group_by(.) | any(.[]; length > 1))
    then refuse("duplicate-key"; "repeats a key, and only the last occurrence is read")
  else
    [$ev[] | select(length == 2)] as $leaves
    | ($text | ltrimstr("﻿") | split("\\\\") | cat | split("\\\"") | cat
       | split("\"")) as $parts
    | ([range(0; $parts | length; 2) as $i | $parts[$i]] | sep(" ")
       | reduce ("{", "}", "[", "]", ":", ",", "\t", "\n", "\r") as $c (.; split($c) | sep(" "))
       | split(" ") | map(select(length > 0))) as $literals
    | if $literals
         != [$leaves[] | .[1] | select(type == "number" or type == "boolean" or type == "null")
             | if type == "number" then . + 0 else . end | tojson]
        then refuse("inexact-literal"; "spells a number or literal other than as jq reads it (for example 1.0, 01, NaN, or more digits than a double holds)")
      elif any(range(1; $parts | length; 2) as $i | $parts[$i]; test("\\\\u[dD][89a-fA-F]"))
        then refuse("inexact-literal"; "escapes a surrogate code point")
      elif $leaves != [$strict[0] | leaves]
        then refuse("not-one-object"; "is read differently by the stream reader and the strict JSON parser")
      else
        [$leaves[] | select(.[0][0] == "requirements")] as $r
        | {code: null,
           top: ([$leaves[] | select(.[0][0] != "requirements")] | sort),
           req: (if $r == [[["requirements"], []]] then []
                 elif ($r | length) > 0
                      and all($r[]; (.[0] | length) >= 2 and (.[0][1] | type) == "number")
                   then $r | group_by(.[0][1]) | map(map([.[0][2:], .[1]]) | sort)
                 else null end)}
        + roots($leaves)
      end
  end
  end'

# _scope_read_side <file> <side> <out> — 0 with the side read into <out>; 1
# with the refusal set. The size is bounded by the caller before the blob is
# read, and the bytes are checked before jq sees them.
_scope_read_side() {
  local f="$1" side="$2" out="$3" code reason
  _scope_plain_text "$f" "$side" || return 1
  if ! jq -n --stream --rawfile text "$f" \
         --arg default_roots "$_SCOPE_DEFAULT_ROOTS" --argjson max_roots "$_SCOPE_MAX_ROOTS" \
         --argjson max_depth "$_SCOPE_MAX_MANIFEST_DEPTH" --argjson max_path_bytes "$_SCOPE_MAX_PATH_BYTES" \
         "$_SCOPE_READ_JQ" "$f" >"$out" 2>/dev/null; then
    _scope_refuse not-one-object "its ${side} content is not valid JSON"
    return 1
  fi
  code="$(jq -r '.code // empty' "$out")" \
    || _scope_stop "the ${side} reading of ${_SCOPE_MANIFEST_REL} could not be read back"
  [ -z "$code" ] && return 0
  reason="$(jq -r '.reason' "$out")" \
    || _scope_stop "the ${side} reading of ${_SCOPE_MANIFEST_REL} could not be read back"
  case "$code" in
    not-one-object|too-deep|too-large|duplicate-key|inexact-literal) _scope_refuse "$code" "its ${side} content ${reason}" ;;
    *) _scope_stop "the ${side} reading of ${_SCOPE_MANIFEST_REL} returned an unknown result" ;;
  esac
  return 1
}

# _scope_blob_size_ok <object-id> <side> — the blob is no larger than the cap,
# asked of git before a byte of it is read.
_scope_blob_size_ok() {
  local size
  size="$(git -C "$_scope_ws" cat-file -s "$1" 2>/dev/null)" \
    || _scope_stop "the ${2} size of ${_SCOPE_MANIFEST_REL} could not be read"
  case "$size" in ''|*[!0-9]*) _scope_stop "the ${2} size of ${_SCOPE_MANIFEST_REL} is not a number" ;; esac
  [ "${#size}" -le 12 ] && [ "$size" -le "$_SCOPE_MAX_MANIFEST_BYTES" ] && return 0
  _scope_refuse too-large "its ${2} content is larger than ${_SCOPE_MAX_MANIFEST_BYTES} bytes"
  return 1
}

# _scope_under_roots <path> — the path lies below one of the validated test
# roots in $_scope_tmp/roots (one per line, printable ASCII, normalised).
# `case` compares strings; a quoted root is matched literally, never as a glob.
_scope_under_roots() {
  local r
  while IFS= read -r r; do
    [ -n "$r" ] || continue
    case "$1" in "$r"/*) return 0 ;; esac
  done <"$_scope_tmp/roots"
  return 1
}

# _scope_raw_fields <meta> — split one `git diff --raw` record header
# (`:<srcmode> <dstmode> <srcoid> <dstoid> <status>`) into _sr_*; non-zero when
# it is not that shape.
_scope_raw_fields() {
  local rest
  case "$1" in :*) ;; *) return 1 ;; esac
  rest="${1#:}"
  IFS=' ' read -r _sr_sm _sr_dm _sr_so _sr_do _sr_st _sr_extra <<<"$rest" || return 1
  [ -n "$_sr_st" ] && [ -z "$_sr_extra" ] || return 1
  [[ "$_sr_so" =~ $_SCOPE_OID_RE ]] && [[ "$_sr_do" =~ $_SCOPE_OID_RE ]] || return 1
  return 0
}

# _scope_admit_manifest — 0 when the out-of-surface manifest edit is the one
# admitted shape, its added ids written to $_scope_tmp/added; 1 with
# _scope_refusal_code/_reason set otherwise. A git step that fails stops the
# whole check (65); it never turns into either answer.
_scope_admit_manifest() {
  local meta path found="" m_so m_do code

  # 1. The manifest's own record: modified in place, as a regular file.
  while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
    [ "$path" = "$_SCOPE_MANIFEST_REL" ] || continue
    _scope_raw_fields "$meta" || _scope_stop "the diff record for ${_SCOPE_MANIFEST_REL} is not in the expected form"
    found=1
    break
  done <"$_scope_tmp/raw"
  [ -n "$found" ] || _scope_stop "${_SCOPE_MANIFEST_REL} is in the changed-file list but not in the diff records"
  if [ "$_sr_st" != "M" ] || [ "$_sr_sm" != "$_sr_dm" ]; then
    _scope_refuse not-modified "the change creates, deletes or retypes it rather than editing it in place"
    return 1
  fi
  case "$_sr_sm" in
    100644|100755) ;;
    *) _scope_refuse not-modified "it is not a regular file (mode ${_sr_sm})"; return 1 ;;
  esac
  m_so="$_sr_so"
  m_do="$_sr_do"

  # 2. Both sides, as data: bounded in size before a byte is read, checked
  #    byte by byte before jq sees them, then each read ONCE (_SCOPE_READ_JQ).
  _scope_blob_size_ok "$m_so" base || return 1
  _scope_blob_size_ok "$m_do" changed || return 1
  # DEFERRED: AB#1085 S5 S7 S8 R2 R3 R5 R6 R7
  git -C "$_scope_ws" cat-file blob "$m_so" >"$_scope_tmp/manifest.base" 2>/dev/null \
    || _scope_stop "the base content of ${_SCOPE_MANIFEST_REL} could not be read"
  git -C "$_scope_ws" cat-file blob "$m_do" >"$_scope_tmp/manifest.head" 2>/dev/null \
    || _scope_stop "the changed content of ${_SCOPE_MANIFEST_REL} could not be read"
  _scope_read_side "$_scope_tmp/manifest.base" base "$_scope_tmp/side.base" || return 1
  _scope_read_side "$_scope_tmp/manifest.head" changed "$_scope_tmp/side.head" || return 1

  # 3. The comparison, of the two readings (never of the blobs again). Head's
  #    array, with the added entries taken out, must BE base's array: walking
  #    head, an entry equal to base's next one is kept; anything else must be a
  #    well-formed new entry. An added entry's id is never one base declares,
  #    so an added entry never equals a base entry and the walk has exactly one
  #    reading. The walk's state is one index, so it is linear: no array or
  #    object grows inside it (jq 1.6 copies either on every update).
  jq -n --slurpfile b "$_scope_tmp/side.base" --slurpfile h "$_scope_tmp/side.head" \
        --arg re "$_SCOPE_ID_JQ" --argjson max "$_SCOPE_MAX_ADDED_IDS" '
    $b[0] as $B | $h[0] as $H
    | if $B.req == null or $H.req == null then {code: "no-requirements-array"}
      elif $B.top != $H.top then {code: "other-field-changed"}
      else
        $B.req as $BR | ($BR | length) as $nb
        | ([$BR[][] | select(.[0] == ["id"] and (.[1] | type) == "string") | {key: .[1], value: true}]
           | from_entries) as $declared
        | (reduce $H.req[] as $e (0; if . < $nb and $e == $BR[.] then . + 1 else . end)) as $kept
        | [foreach $H.req[] as $e ([0, false];
             if .[0] < $nb and $e == $BR[.[0]] then [.[0] + 1, true] else [.[0], false] end;
             if .[1] then empty
             elif ($e | length) == 1 and $e[0][0] == ["id"] and ($e[0][1] | type) == "string"
                  and ($e[0][1] | test($re))
               then (if $declared[$e[0][1]] == true then {code: "existing-entries-changed"}
                     else {id: $e[0][1]} end)
             else {code: "entry-shape"} end)] as $extra
        | [$extra[] | .id // empty] as $ids
        | (first($extra[] | .code // empty) // null) as $bad
        | if $bad != null then {code: $bad}
          elif $kept != $nb then {code: "existing-entries-changed"}
          elif ($ids | length) == 0 then {code: "adds-nothing"}
          elif ($ids | length) > $max then {code: "too-many-ids"}
          elif ($ids | unique | length) != ($ids | length) then {code: "duplicate-id"}
          else {code: null, added: $ids}
          end
      end' >"$_scope_tmp/compare" 2>/dev/null \
    || _scope_stop "the base and changed ${_SCOPE_MANIFEST_REL} could not be compared"

  code="$(jq -r '.code // empty' "$_scope_tmp/compare")" \
    || _scope_stop "the manifest comparison could not be read back"
  case "$code" in
    "") ;;
    no-requirements-array)
      _scope_refuse "$code" "base or changed content has no 'requirements' array"; return 1 ;;
    other-field-changed)
      _scope_refuse "$code" "a field other than 'requirements' changed"; return 1 ;;
    existing-entries-changed)
      _scope_refuse "$code" "an existing entry was removed, edited or moved"; return 1 ;;
    entry-shape)
      _scope_refuse "$code" "an added entry is not exactly {\"id\": \"REQ-N\"}"; return 1 ;;
    duplicate-id)
      _scope_refuse "$code" "an id is added more than once"; return 1 ;;
    adds-nothing)
      _scope_refuse "$code" "it adds no requirement id"; return 1 ;;
    too-many-ids)
      _scope_refuse "$code" "it adds more than ${_SCOPE_MAX_ADDED_IDS} requirement ids"; return 1 ;;
    *) _scope_stop "the manifest comparison returned an unknown result" ;;
  esac
  jq -r '.added[]' "$_scope_tmp/compare" >"$_scope_tmp/added" \
    || _scope_stop "the added ids could not be read back"

  # 3b. Where a naming test may live: the base manifest's test roots, as the
  #     adoption check validates them (identical at head: no other field
  #     changed). A test outside them is one the adoption scan never reads.
  if [ "$(jq -r 'has("roots")' "$_scope_tmp/side.base")" != "true" ]; then
    _scope_refuse test-roots-unusable "$(jq -r '.roots_error // "its test_roots could not be read"' "$_scope_tmp/side.base")"
    return 1
  fi
  jq -r '.roots[]' "$_scope_tmp/side.base" >"$_scope_tmp/roots" \
    || _scope_stop "the test roots could not be read back"

  # 4. Every added id is named by this change: an annotation at head, in a
  #    test file inside the declared surface AND under a test root, that the
  #    same path did not carry at base.
  : >"$_scope_tmp/named"
  while IFS= read -r -d '' meta && IFS= read -r -d '' path; do
    [ "$path" != "$_SCOPE_MANIFEST_REL" ] || continue
    _scope_raw_fields "$meta" || _scope_stop "a diff record is not in the expected form"
    case "$_sr_dm" in 100644|100755) ;; *) continue ;; esac
    _scope_is_test_file "$path" || continue
    _scope_under_roots "$path" || continue
    hook_path_matches "$path" "${_scope_globs[@]}" || continue
    _scope_ids_in_blob "$_sr_do" "$_scope_tmp/ids.head" \
      || _scope_stop "a changed test file could not be read for the ids it names"
    : >"$_scope_tmp/ids.base"
    case "$_sr_sm" in
      100644|100755)
        _scope_ids_in_blob "$_sr_so" "$_scope_tmp/ids.base" \
          || _scope_stop "a changed test file's base content could not be read for the ids it names" ;;
    esac
    LC_ALL=C comm -23 "$_scope_tmp/ids.head" "$_scope_tmp/ids.base" >>"$_scope_tmp/named" \
      || _scope_stop "the ids a changed test file adds could not be computed"
  done <"$_scope_tmp/raw"

  jq -n --rawfile added "$_scope_tmp/added" --rawfile named "$_scope_tmp/named" '
      ($named | split("\n") | map(select(length > 0) | {key: ., value: true}) | from_entries) as $n
      | $added | split("\n") | map(select(length > 0 and ($n[.] != true)))' \
    >"$_scope_tmp/unnamed" 2>/dev/null \
    || _scope_stop "the added ids could not be compared with the ids the change's tests name"
  if [ "$(jq 'length' "$_scope_tmp/unnamed")" != "0" ]; then
    _scope_refuse unnamed-id "no test added by this change names $(jq -r '(.[:10] | join(", ")) + (if length > 10 then " (and \(length - 10) more)" else "" end)' "$_scope_tmp/unnamed")"
    return 1
  fi
  return 0
}

# =============================================================================
# main
# =============================================================================

_scope_ws=""
_scope_base=""
_scope_map=""
_scope_item=""
_scope_surface_file=""
_scope_surface_source=""
_scope_origin=""
_scope_globs=()

while [ "$#" -gt 0 ]; do
  case "$1" in
    --worktree) [ "$#" -ge 2 ] || _scope_usage; _scope_ws="$2"; shift 2 ;;
    --base) [ "$#" -ge 2 ] || _scope_usage; _scope_base="$2"; shift 2 ;;
    --glob) [ "$#" -ge 2 ] || _scope_usage; _scope_globs+=("$2"); _scope_surface_source="--glob"; shift 2 ;;
    --surface-file) [ "$#" -ge 2 ] || _scope_usage; _scope_surface_file="$2"; shift 2 ;;
    --conflict-map) [ "$#" -ge 2 ] || _scope_usage; _scope_map="$2"; shift 2 ;;
    --item) [ "$#" -ge 2 ] || _scope_usage; _scope_item="$2"; shift 2 ;;
    --quiet) _scope_quiet=1; shift ;;
    -h|--help) _scope_usage ;;
    *) echo "check-scope.sh: unknown argument '$1'" >&2; _scope_usage ;;
  esac
done

[ -n "$_scope_ws" ] || _scope_usage
[ -n "$_scope_base" ] || _scope_usage

{ type -P jq >/dev/null 2>&1 && jq -n true >/dev/null 2>&1; } || _scope_stop "jq is required"

# --- the worktree ------------------------------------------------------------
#
# The toplevel must BE the given directory: a path one level inside the main
# checkout resolves to a perfectly valid repository and would compare the wrong
# tree's diff against this item's surface.
_scope_top="$(git -C "$_scope_ws" rev-parse --show-toplevel 2>/dev/null)" \
  || _scope_stop "'$_scope_ws' is not a git worktree"
_scope_ws_abs="$(cd "$_scope_ws" 2>/dev/null && pwd -P)" \
  || _scope_stop "'$_scope_ws' cannot be resolved"
_scope_top_abs="$(cd "$_scope_top" 2>/dev/null && pwd -P)" \
  || _scope_stop "'$_scope_top' cannot be resolved"
[ "$_scope_ws_abs" = "$_scope_top_abs" ] \
  || _scope_stop "'$_scope_ws' is not the toplevel of its worktree (that is $_scope_top)"

# A base that names no commit makes `git diff <base>...HEAD` produce nothing,
# and an empty diff reads exactly like a clean one.
git -C "$_scope_ws" rev-parse --verify --quiet "${_scope_base}^{commit}" >/dev/null \
  || _scope_stop "base '${_scope_base}' does not resolve to a commit"

# --- the declared surface ----------------------------------------------------

if [ -n "$_scope_surface_file" ]; then
  [ -f "$_scope_surface_file" ] || _scope_stop "surface file '$_scope_surface_file' not found"
  _scope_surface_source="--surface-file"
  while IFS= read -r _g; do
    [ -n "$_g" ] || continue
    case "$_g" in '#'*) continue ;; esac
    _scope_globs+=("$_g")
  done <"$_scope_surface_file"
fi

if [ -n "$_scope_map" ]; then
  [ -f "$_scope_map" ] || _scope_stop "conflict map '$_scope_map' not found"
  jq -e . "$_scope_map" >/dev/null 2>&1 || _scope_stop "conflict map '$_scope_map' is not valid JSON"
  [ -n "$_scope_item" ] || _scope_stop "--conflict-map needs --item to know whose surface to use"

  # THE MAP IS THE RECORD. A --glob beside a --conflict-map used to win
  # silently, which means the surface that was approved at the batch gate could
  # be replaced, at the moment of checking, by a wider one nobody saw — and the
  # output named neither. Refuse the combination outright instead of choosing a
  # precedence: whoever needs a different surface is describing a different
  # plan, and that belongs in the map.
  [ "${#_scope_globs[@]}" -eq 0 ] \
    || _scope_stop "--glob/--surface-file cannot be combined with --conflict-map; the map is the record of the approved surface"
  [ -z "$_scope_surface_file" ] \
    || _scope_stop "--surface-file cannot be combined with --conflict-map; the map is the record of the approved surface"

  jq -e --arg id "$_scope_item" '[.items[]? | select(.id == $id)] | length == 1' "$_scope_map" \
    >/dev/null 2>&1 || _scope_stop "the conflict map has no entry for '$_scope_item'"

  # A surface the map recorded as undeclared, or as DERIVED WITHOUT APPROVAL,
  # never bought a track — and it cannot certify a diff either. Checking only
  # the first case (the original defect here) let a derivation nobody approved
  # act as the authority on what this item was allowed to touch.
  _scope_origin="$(jq -r --arg id "$_scope_item" \
    '.items[] | select(.id == $id) | .origin' "$_scope_map")"
  [ "$_scope_origin" != "undeclared" ] \
    || _scope_stop "'$_scope_item' has no declared file surface in the conflict map"
  if [ "$_scope_origin" = "derived" ]; then
    jq -e --arg id "$_scope_item" \
      '.items[] | select(.id == $id) | .derivation_approved == true' "$_scope_map" \
      >/dev/null 2>&1 \
      || _scope_stop "'$_scope_item' has a DERIVED file surface whose derivation is not marked approved — it cannot certify this change"
  fi

  _scope_surface_source="conflict-map"
  while IFS= read -r _g; do
    [ -n "$_g" ] || continue
    _scope_globs+=("$_g")
  done < <(jq -r --arg id "$_scope_item" \
            '.items[] | select(.id == $id) | .surface[]?' "$_scope_map")
fi

[ "${#_scope_globs[@]}" -gt 0 ] \
  || _scope_stop "no declared file surface was given — there is nothing to compare the diff against"

for _g in "${_scope_globs[@]}"; do
  _plan_valid_glob "$_g" || _scope_stop "declared surface contains an unusable glob"
done

# --- the matcher -------------------------------------------------------------
#
# DRAIN_HOOK_LIB is SOURCED by the loader, so a value pointing anywhere is code
# execution AND a complete bypass of this check: a lib defining
# `hook_path_matches() { return 0; }` makes every changed file "inside the
# surface". The loader refuses anything but this repository's own
# home/hooks/lib.sh, and refuses that path if it is a symlink (rc 2); that
# refusal is reported here rather than quietly falling back, and the matcher
# that DID load is announced and reported in the finding.
_scope_matcher_rc=0
_plan_load_matcher || _scope_matcher_rc=$?
case "$_scope_matcher_rc" in
  0) _scope_announce "matcher: ${_PLAN_MATCHER}" ;;
  2) _scope_stop "DRAIN_HOOK_LIB ('${DRAIN_HOOK_LIB:-}') is not this repository's own matcher (only <repo>/home/hooks/lib.sh, not a symlink) — refusing to source it" ;;
  *) _scope_stop "hook_path_matches is unavailable — the gate's own glob matcher could not be loaded" ;;
esac

# --- the diff ----------------------------------------------------------------
#
# --no-renames is load-bearing, and the direction it matters is the one that is
# easy to get backwards. `--name-only` with rename detection ON reports a moved
# file at its DESTINATION only — so a file moved INTO the declared surface is
# reported solely as the (in-surface) path it arrived at, and the DELETION it
# left behind outside the surface vanishes from the diff. Deleting a file
# nobody declared is exactly the out-of-scope change this check exists to
# catch, and rename detection is what would hide it. With --no-renames both
# halves are reported, and the excess is visible.
_scope_changed="$(git -C "$_scope_ws" diff --name-only --no-renames "${_scope_base}"...HEAD --)" \
  || _scope_stop "the diff against '${_scope_base}' could not be computed"

# Uncommitted work is invisible to base...HEAD. Publishing already requires a
# clean tree, so this is a warning about the comparison's reach, not a verdict.
if [ -n "$(git -C "$_scope_ws" status --porcelain)" ]; then
  _scope_announce "WARNING: the worktree is dirty — uncommitted changes are NOT part of this comparison"
fi

_scope_tmp="$(mktemp -d "${TMPDIR:-/tmp}/check-scope.XXXXXX")"
trap 'rm -rf "$_scope_tmp"' EXIT
: >"$_scope_tmp/excess"

_scope_n=0
while IFS= read -r _f; do
  [ -n "$_f" ] || continue
  _scope_n=$((_scope_n + 1))
  if ! hook_path_matches "$_f" "${_scope_globs[@]}"; then
    printf '%s\n' "$_f" >>"$_scope_tmp/excess"
  fi
done <<<"$_scope_changed"

# --- whose track does the excess reach into? ---------------------------------
#
# An excess file is this item's problem; an excess file that another in-flight
# item declared is THAT TRACK's problem too, and it has to stop as well — it
# may already be writing the same file.
#
# Computed on the WHOLE excess, BEFORE the manifest admission below: a
# manifest another track declares is a file two tracks write, whatever shape
# this change gives it, so it is never admitted and that track is told too.
: >"$_scope_tmp/intersects"
if [ -n "$_scope_map" ] && [ -s "$_scope_tmp/excess" ]; then
  while IFS= read -r _other; do
    [ -n "$_other" ] || continue
    [ "$_other" = "$_scope_item" ] && continue
    _other_globs=()
    while IFS= read -r _g; do
      [ -n "$_g" ] || continue
      _other_globs+=("$_g")
    done < <(jq -r --arg id "$_other" '.items[] | select(.id == $id) | .surface[]?' "$_scope_map")
    [ "${#_other_globs[@]}" -gt 0 ] || continue
    : >"$_scope_tmp/hit"
    while IFS= read -r _f; do
      [ -n "$_f" ] || continue
      if hook_path_matches "$_f" "${_other_globs[@]}"; then
        printf '%s\n' "$_f" >>"$_scope_tmp/hit"
      fi
    done <"$_scope_tmp/excess"
    [ -s "$_scope_tmp/hit" ] || continue
    _other_track="$(jq -r --arg id "$_other" '.items[] | select(.id == $id) | .track' "$_scope_map")"
    jq -Rsc --arg id "$_other" --arg track "$_other_track" \
      'split("\n") | map(select(length > 0)) | {item:$id, track:$track, paths:.}' \
      <"$_scope_tmp/hit" >>"$_scope_tmp/intersects"
  done < <(jq -r '.items[]?.id' "$_scope_map")
fi

# --- the one admitted edit outside the surface -------------------------------
#
# Only ever REMOVES the manifest from the excess, and only when every rule in
# the header holds; it adds nothing to the surface and judges no other file.
# An admitted manifest is in no `.intersects` entry (see above), so the
# intersects stay true of the excess that is left.
: >"$_scope_tmp/admitted"
: >"$_scope_tmp/not_admitted"
_scope_admitted=no
if grep -qxF -- "$_SCOPE_MANIFEST_REL" "$_scope_tmp/excess"; then
  _scope_rc=0
  if [ -s "$_scope_tmp/intersects" ]; then
    jq -e -s --arg path "$_SCOPE_MANIFEST_REL" 'any(.[]; any(.paths[]; . == $path))' \
      "$_scope_tmp/intersects" >/dev/null 2>&1 || _scope_rc=$?
  else
    _scope_rc=1
  fi
  case "$_scope_rc" in
    0) _scope_refuse another-track-declares-it \
         "another in-flight track's surface covers it, so two tracks would write it (see .intersects)" \
         || true
       _scope_admitted=no ;;
    1) git -C "$_scope_ws" diff --raw -z --no-abbrev --no-renames "${_scope_base}"...HEAD -- >"$_scope_tmp/raw" \
         || _scope_stop "the diff records against '${_scope_base}' could not be computed"
       if _scope_admit_manifest; then _scope_admitted=yes; else _scope_admitted=no; fi ;;
    *) _scope_stop "the tracks the excess intersects could not be read back" ;;
  esac
  if [ "$_scope_admitted" = yes ]; then
    _scope_rc=0
    grep -vxF -- "$_SCOPE_MANIFEST_REL" "$_scope_tmp/excess" >"$_scope_tmp/excess.kept" || _scope_rc=$?
    [ "$_scope_rc" -le 1 ] || _scope_stop "the admitted manifest could not be taken out of the excess"
    mv "$_scope_tmp/excess.kept" "$_scope_tmp/excess" \
      || _scope_stop "the admitted manifest could not be taken out of the excess"
    jq -Rsc --arg path "$_SCOPE_MANIFEST_REL" \
      '{path:$path, rule:"adds-ids-its-own-new-tests-name", added_ids:(split("\n") | map(select(length > 0)))}' \
      <"$_scope_tmp/added" >"$_scope_tmp/admitted" \
      || _scope_stop "the admission could not be recorded"
    _scope_announce "admitted outside the surface: ${_SCOPE_MANIFEST_REL} only adds $(tr '\n' ' ' <"$_scope_tmp/added")— each named by a test this change adds"
  else
    jq -nc --arg path "$_SCOPE_MANIFEST_REL" --arg code "$_scope_refusal_code" \
          --arg reason "$_scope_refusal_reason" '{path:$path, code:$code, reason:$reason}' \
      >"$_scope_tmp/not_admitted" \
      || _scope_stop "the refused admission could not be recorded"
    _scope_announce "${_SCOPE_MANIFEST_REL} is not admitted outside the surface (${_scope_refusal_code}): ${_scope_refusal_reason}"
  fi
fi

_scope_excess_json="$(jq -Rsc 'split("\n") | map(select(length > 0))' <"$_scope_tmp/excess")"
_scope_excess_n="$(printf '%s' "$_scope_excess_json" | jq 'length')"

# The finding names the SURFACE it judged against and where that surface came
# from. Without those two fields "within_surface: true" is unfalsifiable after
# the fact — it could have been judged against the approved map or against
# whatever glob the invocation happened to carry, and a reader cannot tell.
_scope_surface_json="$(printf '%s\n' "${_scope_globs[@]}" \
  | jq -Rsc 'split("\n") | map(select(length > 0))')"

jq -n --arg item "${_scope_item:-unnamed}" --arg base "$_scope_base" \
      --arg worktree "$_scope_ws_abs" \
      --arg matcher "${_PLAN_MATCHER:-}" \
      --arg surface_source "${_scope_surface_source:-unspecified}" \
      --arg origin "${_scope_origin:-declared}" \
      --argjson surface "$_scope_surface_json" \
      --argjson changed "$_scope_n" \
      --argjson excess "$_scope_excess_json" \
      --slurpfile intersects "$_scope_tmp/intersects" \
      --slurpfile admitted "$_scope_tmp/admitted" \
      --slurpfile not_admitted "$_scope_tmp/not_admitted" \
  '{item:$item, base:$base, worktree:$worktree, matcher:$matcher,
    surface:$surface, surface_source:$surface_source, origin:$origin,
    changed:$changed,
    within_surface: ($excess | length == 0),
    excess:$excess, intersects:$intersects,
    admitted:$admitted, not_admitted:$not_admitted}'

if [ "$_scope_excess_n" -eq 0 ]; then
  _scope_announce "${_scope_item:-the change}: ${_scope_n} changed file(s), all inside the declared surface"
  exit 0
fi

_scope_announce "OUT OF SCOPE: ${_scope_item:-the change} changed ${_scope_excess_n} file(s) outside its declared surface:"
while IFS= read -r _f; do
  [ -n "$_f" ] || continue
  _scope_announce "  - $_f"
done <"$_scope_tmp/excess"
_scope_announce "the item STOPS here — it is not proposed until the surface or the change is corrected"
while IFS= read -r _line; do
  [ -n "$_line" ] || continue
  _scope_announce "STOP THAT TRACK TOO: $_line"
done < <(jq -r '"\(.track) (\(.item)) — its surface covers \(.paths | join(", "))"' \
           "$_scope_tmp/intersects" 2>/dev/null)
exit 3
