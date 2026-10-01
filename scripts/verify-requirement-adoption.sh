#!/usr/bin/env bash
#
# verify-requirement-adoption.sh — REQ-636. Does this repository actually
# practise requirement-mapped verification, or does it merely say it does?
#
# THE PROBLEM. Every governance mechanism in this harness assumes a repo where
# a requirement can be traced to the test that proves it: the drain's
# verification bar, `record-verification.sh`'s release write-back, the
# falsification manifest, the whole Requirements-to-Release model. That
# assumption was never checked. A repo with no requirements manifest at all, or
# with a suite whose tests name no requirement, drained exactly like one that
# had both — the harness just quietly produced evidence nothing could be mapped
# back to. "Adopt the model" was prose in an onboarding doc, and prose is not a
# control: an agent that skips it is indistinguishable from one that followed
# it. This script is the mechanical form of that instruction.
#
# WHAT ADOPTION MEANS HERE. Two artifacts, both required, each catching the
# other's decay:
#
#   1. A REQUIREMENTS MANIFEST — `.claude/requirements.json` — declaring the
#      requirement ids this component commits to verify. It lives beside
#      `.claude/gate.json` because that is the one directory a harness-onboarded
#      repo is guaranteed to have; `tests/`, `docs/` and `spec/` are all
#      project-shaped, `.claude/` is not.
#   2. TESTS CARRYING `@verifies REQ-NNN` ANNOTATIONS — the same annotation
#      `docs/work-item-schema.md` § 3 defines and `scripts/record-verification.sh`
#      harvests at release time.
#
# The check is the SET COMPARISON between them, in BOTH directions, because
# each direction alone is gameable:
#
#   * `unmapped_requirements` — declared in the manifest, proven by no test.
#     This is the honest onboarding gap: a repo that has written down what it
#     must verify and has not yet verified it.
#   * `undeclared_requirements` — annotated in a test, absent from the manifest.
#     This is the anti-drift direction, and it is why the manifest cannot be
#     satisfied by declaring nothing: a manifest that stops describing the suite
#     is as broken as one that was never written.
#
# A manifest that declares zero requirements, or a suite with zero annotations,
# is adoption-INCOMPLETE — not "nothing to check, proceed". Emptiness is the
# state this whole check exists to catch, so it can never be the state that
# passes it.
#
# SEVERITY IS NOT A FLAG. It is read from the repo's resolved governance
# posture — `scripts/governance-profile.sh`'s `dials.adoption` — so the same
# input cannot produce a refusal or a shrug depending on how the caller was
# invoked:
#
#   adoption=enforce  ->  incomplete adoption EXITS 3 (the drain stops)
#   adoption=warn     ->  incomplete adoption is announced, EXIT 0 (the
#                         declared adoption phase; R1 `adopting` resolves here)
#
# An UNDECLARED posture resolves to the most-governed profile, so "forgot to
# declare" gets `enforce` — the secure default is the resolver's guarantee, not
# a default repeated here.
#
# NEVER FAIL OPEN. Every way this check can fail to reach an answer — jq
# missing, the repo unreadable, the posture unresolvable, the manifest absent,
# a directory, unreadable, unparseable, ambiguous, or the wrong shape — ends in
# a refusal (exit 3) or a stop (exit 65), with a named message. There is no
# path on which "I could not tell" means "proceed". That is the specific
# failure this gate replaces: an agent reading an onboarding doc and deciding
# the repo probably complied.
#
# THE TARGET REPO IS UNTRUSTED. It is the whole point of the check that this
# may be pointed at a repository nobody has reviewed. Consequently:
#   * The RESOLVER this runs is the harness's own copy, addressed from this
#     script's location — never the target's. A target that ships its own
#     `scripts/governance-profile.sh` could otherwise choose its own severity,
#     which is the same class of defect as a queue gate running the tree it is
#     judging (AB#594 security review, F1).
#   * Nothing read out of the manifest is interpolated into a shell command.
#     Declared test roots reach `find` as argv elements, never as text.
#   * Values echoed into a diagnostic are sanitized: every control character
#     removed and the length bounded, so a crafted requirement id cannot forge
#     a second `drain[adoption]:` line, repaint a terminal, or bury the rest of
#     the message (the same guarantee `scripts/governance-profile.sh` makes,
#     implemented the same way — see san()/san_path() below).
#   * The manifest must READ THE WAY IT RESOLVES: duplicate keys, several
#     concatenated top-level values, an empty file and a non-object root are
#     refused rather than interpreted, because a parser keeping the last
#     occurrence while a reviewer reads the first is a silent-downgrade
#     primitive.
#
# Usage:
#   verify-requirement-adoption.sh [--repo DIR] [--manifest PATH] [--quiet]
#       Check adoption and print the report as JSON on stdout.
#   verify-requirement-adoption.sh --repo DIR --print-manifest
#       Render a manifest derived from the repo's CURRENT annotations, for an
#       operator to review and commit. Regeneration aid only: it resolves no
#       posture and enforces nothing.
#
# Exit:
#   0   adoption complete — or incomplete under `adoption=warn`, announced
#   3   adoption incomplete under `adoption=enforce` — REFUSED
#   64  usage error
#   65  cannot determine (fail closed): jq missing, repo unreadable, or the
#       governance posture could not be resolved

if [ -z "${BASH_VERSION:-}" ]; then
  echo "verify-requirement-adoption.sh requires bash (run with bash or from a bash shell)" >&2
  exit 64  # EX_USAGE
fi

set -euo pipefail

# The annotation grammar, in ONE place. It is deliberately comment-leader
# agnostic — `#`, `//` and `--` all introduce it in some language this may be
# pointed at — so what is anchored is the TOKEN, not the syntax around it. The
# leading alternation stops `@unverifies` and `foo@verifies` from counting.
_ADOPT_ANNOTATION='(^|[^[:alnum:]_])@verifies[[:space:]]+REQ-[0-9]+'

# Where the manifest lives, relative to the repo. Stated once; the messages and
# the docs both read it from here.
_ADOPT_MANIFEST_REL='.claude/requirements.json'

# Test roots used when the manifest declares none: every one of these that
# actually exists is scanned. A single hard-coded `tests` would refuse a repo
# for the crime of spelling its directory `test`, and a refusal that is really
# a spelling opinion is how a gate gets switched off. Newline-separated, like
# every other path list here, so the iteration never depends on word splitting.
_ADOPT_DEFAULT_ROOTS='tests
test
spec'

# -----------------------------------------------------------------------------
# Diagnostics. STDERR IS A CONTRACT: one line per message, printable characters
# only, every untrusted value bounded. san()/san_path() are the same guards
# scripts/governance-profile.sh carries, kept byte-identical in behaviour on
# purpose — a second, subtly weaker sanitizer is worse than none, because it
# looks like the check is covered.
# -----------------------------------------------------------------------------

# san <string> — strip ALL of \000-\037 plus \177 (TAB, LF and CR included:
# those three are precisely what forges an extra line) and bound to 80
# characters, marking anything that was cut so a truncation can never be
# mistaken for the real value.
san() {
  local s cut
  s="$(printf '%s' "$1" | tr -d '\000-\037\177')"
  cut="$(printf '%s' "$s" | cut -c1-80)"
  if [ "${#s}" -gt "${#cut}" ]; then
    printf '%s...' "$cut"
  else
    printf '%s' "$cut"
  fi
}

# san_path <path> — same control-character guarantee, bounded from the LEFT: a
# path's informative end is its tail, and head-truncating one tells an operator
# nothing about which file was rejected.
san_path() {
  local s n
  s="$(printf '%s' "$1" | tr -d '\000-\037\177')"
  n=120
  if [ "${#s}" -gt "$n" ]; then
    printf '...%s' "$(printf '%s' "$s" | cut -c"$(( ${#s} - n + 1 ))-")"
  else
    printf '%s' "$s"
  fi
}

_adopt_quiet=0

# The assembled message is stripped too — belt and braces, so a future caller
# that forgets san() on a new interpolation still cannot emit a second line.
# Bounding stays san()'s job, per untrusted value, at each call site.
_adopt_say() {
  if [ "$_adopt_quiet" -eq 1 ]; then
    return 0
  fi
  printf '  drain[adoption]: %s\n' "$(printf '%s' "$*" | tr -d '\000-\037\177')" >&2
  return 0
}

_adopt_usage() {
  echo "usage: verify-requirement-adoption.sh [--repo DIR] [--manifest PATH] [--quiet] [--print-manifest]" >&2
  exit 64
}

# A stop is NOT "adoption is fine". It is "this check could not reach an
# answer", and it stops the caller exactly like a refusal does.
_adopt_stop() {
  printf '  drain[adoption]: CANNOT DETERMINE — %s\n' "$(printf '%s' "$1" | tr -d '\000-\037\177')" >&2
  printf '  drain[adoption]: this is NOT '\''adoption is in place'\'' — the drain stops\n' >&2
  exit 65
}

# -----------------------------------------------------------------------------
# CLI
# -----------------------------------------------------------------------------
_adopt_repo="."
_adopt_manifest=""
_adopt_mode="check"

while [ "$#" -gt 0 ]; do
  case "$1" in
    --repo)
      [ "$#" -ge 2 ] || _adopt_usage
      _adopt_repo="$2"; shift 2 ;;
    --manifest)
      [ "$#" -ge 2 ] || _adopt_usage
      _adopt_manifest="$2"; shift 2 ;;
    --print-manifest) _adopt_mode="print-manifest"; shift ;;
    --quiet) _adopt_quiet=1; shift ;;
    -h|--help)
      sed -n '/^# Usage:/,/^# Exit:/p' "${BASH_SOURCE[0]}" | sed 's/^# \{0,1\}//'
      exit 0 ;;
    *) echo "verify-requirement-adoption.sh: unknown argument '$1'" >&2; _adopt_usage ;;
  esac
done

command -v jq >/dev/null 2>&1 || _adopt_stop "jq is required to read the requirements manifest"

[ -d "$_adopt_repo" ] || _adopt_stop "--repo '$(san_path "$_adopt_repo")' is not a directory"
_adopt_repo_abs="$(cd "$_adopt_repo" 2>/dev/null && pwd -P)" \
  || _adopt_stop "--repo '$(san_path "$_adopt_repo")' could not be entered"

if [ -z "$_adopt_manifest" ]; then
  _adopt_manifest="$_adopt_repo_abs/$_ADOPT_MANIFEST_REL"
fi

# The harness's OWN copy of the resolver, addressed from this script rather
# than from the target tree. See the trust note in the header: a target that
# could supply the resolver could choose its own severity.
_adopt_harness_root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd -P)"
_adopt_resolver="$_adopt_harness_root/scripts/governance-profile.sh"

_adopt_tmp="$(mktemp 2>/dev/null)" || _adopt_stop "could not create a temporary file"
# The two sibling names are registered with the trap HERE, before either is
# written, so an exit between creating them and finishing the comparison cannot
# leave them behind.
trap 'rm -f "$_adopt_tmp" "${_adopt_tmp}.declared" "${_adopt_tmp}.annotated"' EXIT

# -----------------------------------------------------------------------------
# Findings. `missing` accumulates one operator-facing line per ABSENT adoption
# artifact; it is what the behaviour means by "name the missing adoption
# artifacts". Every entry is added through jq --arg, never by string assembly,
# so a hostile value cannot break the JSON it is reported in.
# -----------------------------------------------------------------------------
_adopt_missing='[]'
_adopt_add_missing() {
  _adopt_missing="$(jq -c --arg m "$1" '. + [$m]' <<<"$_adopt_missing")"
}

# -----------------------------------------------------------------------------
# The manifest. Read defensively, in the order that lets each failure say what
# is actually wrong instead of blaming the syntax for a permission problem.
# -----------------------------------------------------------------------------
_adopt_manifest_present=false
_adopt_manifest_usable=false

_adopt_read_manifest() {
  local values dups req_count bad dupids dup_rc

  if [ ! -e "$_adopt_manifest" ]; then
    _adopt_add_missing "requirements manifest: no $(san_path "$_adopt_manifest") — declare the requirement ids this component verifies (see docs/requirement-adoption.md)"
    return 0
  fi
  _adopt_manifest_present=true

  if [ ! -f "$_adopt_manifest" ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") exists but is not a regular file"
    return 0
  fi
  if [ ! -r "$_adopt_manifest" ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") is not readable by this process"
    return 0
  fi
  if ! jq empty "$_adopt_manifest" >/dev/null 2>&1; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") is not valid JSON"
    return 0
  fi

  # EXACTLY ONE top-level JSON value, checked before any shape probe. `jq empty`
  # accepts a 0-byte or whitespace-only file — it contains no JSON value, so
  # nothing fails to parse — and every probe below would then pass vacuously.
  # The same count refuses a file holding several concatenated values, which jq
  # reads as a stream and of which only the last would be seen.
  if ! values="$(jq -s 'length' "$_adopt_manifest" 2>/dev/null)"; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") could not be counted as JSON values"
    return 0
  fi
  if [ "$values" -eq 0 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") is empty or holds no JSON value"
    return 0
  fi
  if [ "$values" -gt 1 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") holds $values top-level JSON values, not one — only the last would be read"
    return 0
  fi

  if ! jq -e 'type == "object"' "$_adopt_manifest" >/dev/null 2>&1; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") is valid JSON but not a JSON object"
    return 0
  fi

  # DUPLICATE KEYS. JSON permits them and jq keeps the LAST, while a reviewer,
  # a diff and a grep all see the FIRST — so a manifest can declare one set and
  # resolve to another while reviewing clean. Counted over jq's --stream event
  # sequence, which still contains both occurrences, off the CLOSE event a
  # container emits (path = its last child) together with scalar leaves, so a
  # key counts once whatever its value's shape.
  #
  # SCOPE, stated honestly: top-level keys and the keys INSIDE each
  # `.requirements[]` element — exactly what is read below. Array INDICES are
  # not counted, so a manifest that legitimately repeats a value in some other
  # array is not refused.
  #
  # Keys are base64'd into the line before counting: a JSON key may contain a
  # tab or a newline, which would otherwise split one key across two "lines"
  # and make the count meaningless. Counting is `sort | uniq -d`, i.e. O(n log
  # n) in an external sort rather than a persistent jq object update — the
  # quadratic accumulator is what let a 5 MB declaration hang the resolver, and
  # any target repo this is pointed at can hand us such a file.
  if ! dups="$(jq -rn --stream '
        def occ($depth): select((length == 2 and (.[0]|length) == $depth)
                             or (length == 1 and (.[0]|length) == $depth + 1));
        inputs as $e
        | ($e | occ(1) | "top\t" + ((.[0][0]|tostring)|@base64)),
          ($e | occ(3) | select(.[0][0] == "requirements")
              | "requirements[" + (.[0][1]|tostring) + "]\t" + ((.[0][2]|tostring)|@base64))
      ' "$_adopt_manifest" 2>/dev/null | LC_ALL=C sort | uniq -d)"; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") could not be scanned for duplicate keys"
    return 0
  fi
  if [ -n "$dups" ]; then
    local names
    names="$(printf '%s\n' "$dups" | head -5 \
      | jq -rRs 'split("\n") | map(select(length > 0) | split("\t") | .[0] + "." + (.[1]|@base64d)) | join(", ")' 2>/dev/null)" || names="?"
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") has duplicate key(s) [$(san "$names")] — the last occurrence silently wins, so the file does not read the way it resolves"
    return 0
  fi

  if ! jq -e 'has("requirements") and (.requirements | type == "array")' "$_adopt_manifest" >/dev/null 2>&1; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") has no 'requirements' array — it must list the requirement ids this component verifies"
    return 0
  fi

  # Guarded rather than assumed: the array was just proved to exist, so this
  # cannot fail — and an unguarded `x="$(f)"` under `set -e` is the exact shape
  # that turns an impossible case into an uncontrolled crash with an
  # undocumented exit status.
  req_count="$(jq -r '.requirements | length' "$_adopt_manifest" 2>/dev/null)" || req_count=""
  case "$req_count" in
    ''|*[!0-9]*)
      _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") — the 'requirements' array could not be counted"
      return 0 ;;
  esac
  if [ "$req_count" -eq 0 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") declares no requirements — an empty manifest is the state this check exists to catch, never the state that passes it"
    return 0
  fi

  # Every entry must be an object with a string `id` of exactly REQ-<digits>.
  # \A and \z rather than ^ and $: Oniguruma's $ also matches before a trailing
  # newline, so "REQ-1\n" would pass a ^...$ test and then carry a newline into
  # every set comparison and every message below.
  #
  # jq's `or` short-circuits, which is load-bearing — `.value.id` on a
  # non-object element would otherwise abort the whole program.
  bad="$(jq -r '
      [ .requirements
        | to_entries[]
        | select( (.value | type) != "object"
                  or (.value.id | type) != "string"
                  or ((.value.id | test("\\AREQ-[0-9]+\\z")) | not) )
        | .key ] | length' "$_adopt_manifest" 2>/dev/null)" || bad=""
  if [ -z "$bad" ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") could not be checked for well-formed entries"
    return 0
  fi
  if [ "$bad" -gt 0 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") has $bad entr(y/ies) in 'requirements' that are not an object with a string 'id' of the form REQ-<digits>"
    return 0
  fi

  # Guarded, not assumed, for the same reason the count above is: every entry
  # has just been proved to be an object with a string id, so this cannot fail —
  # but an unguarded `x="$(jq ...)"` under `set -e` turns the impossible case
  # into an uncontrolled exit 5 carrying a raw jq message, which is what the
  # falsification run that neuters the entry check actually produced.
  dup_rc=0
  dupids="$(jq -r '[.requirements[].id] | group_by(.) | map(select(length > 1) | .[0]) | join(", ")' \
    "$_adopt_manifest" 2>/dev/null)" || dup_rc=$?
  if [ "$dup_rc" -ne 0 ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") — the declared ids could not be read back (jq exit $dup_rc)"
    return 0
  fi
  if [ -n "$dupids" ]; then
    _adopt_add_missing "requirements manifest: $(san_path "$_adopt_manifest") declares duplicate requirement id(s) [$(san "$dupids")]"
    return 0
  fi

  _adopt_manifest_usable=true
  return 0
}

# -----------------------------------------------------------------------------
# Test roots. Declared in the manifest (optional) and therefore UNTRUSTED: each
# one is validated as a relative, control-character-free path that resolves
# INSIDE the repo, and reaches `find` as an argv element rather than as text in
# a command. An invalid root is a named finding, never a silently dropped one —
# dropping it would shrink the scanned surface to nothing and read as "no
# annotations", which is the wrong direction to be wrong in silently.
# -----------------------------------------------------------------------------
_adopt_roots=''          # newline-separated, repo-relative, validated
_adopt_roots_declared=false

_adopt_collect_roots() {
  local root abs

  if [ "$_adopt_manifest_usable" = true ] \
     && jq -e 'has("test_roots")' "$_adopt_manifest" >/dev/null 2>&1; then
    if ! jq -e '.test_roots | (type == "array") and (length > 0) and (map(type == "string") | all)' \
         "$_adopt_manifest" >/dev/null 2>&1; then
      _adopt_add_missing "requirements manifest: 'test_roots' must be a non-empty array of relative directory paths"
      return 0
    fi
    _adopt_roots_declared=true
    while IFS= read -r root; do
      case "$root" in
        '') _adopt_add_missing "requirements manifest: 'test_roots' contains an empty path"; continue ;;
        *[[:cntrl:]]*) _adopt_add_missing "requirements manifest: 'test_roots' contains a path with a control character"; continue ;;
        /*) _adopt_add_missing "requirements manifest: test root '$(san_path "$root")' is absolute — roots are relative to the repo"; continue ;;
        '..'|'../'*|*/../*|*/..) _adopt_add_missing "requirements manifest: test root '$(san_path "$root")' escapes the repo with '..'"; continue ;;
      esac
      if [ ! -d "$_adopt_repo_abs/$root" ]; then
        _adopt_add_missing "requirements manifest: declared test root '$(san_path "$root")' is not a directory in this repo"
        continue
      fi
      # Containment against the RESOLVED path, so a symlinked root cannot point
      # the scan at a tree outside the repo (and then report its annotations as
      # this repo's evidence).
      abs="$(cd "$_adopt_repo_abs/$root" 2>/dev/null && pwd -P)" || abs=""
      case "$abs" in
        "$_adopt_repo_abs"|"$_adopt_repo_abs"/*) ;;
        *) _adopt_add_missing "requirements manifest: declared test root '$(san_path "$root")' resolves outside the repo"; continue ;;
      esac
      _adopt_roots="${_adopt_roots}${root}
"
    done < <(jq -r '.test_roots[]' "$_adopt_manifest")
    return 0
  fi

  while IFS= read -r root; do
    [ -n "$root" ] || continue
    if [ -d "$_adopt_repo_abs/$root" ]; then
      _adopt_roots="${_adopt_roots}${root}
"
    fi
  done <<<"$_ADOPT_DEFAULT_ROOTS"
  return 0
}

# _adopt_scan — walk the validated roots and report, on stdout, two lines:
#   <files carrying at least one annotation>
#   <space-separated sorted-unique REQ ids>
#
# `find -type f` never follows a symlink, and every path it emits is ABSOLUTE
# (the roots are joined onto the resolved repo path), so no filename out of the
# target tree can be read by grep as an option — the flag-smuggling shape
# `-exec ... {} +` exists to avoid does not even arise here.
#
# grep's exit status is deliberately discarded: 1 means "no match", which is a
# legitimate answer, and 2 (an unreadable file, say) must ALSO read as "no
# annotation found here". Both directions are fail-CLOSED — fewer annotations
# can only make adoption look less complete, never more.
_adopt_scan() {
  local root files ids n=0
  # `dirs` is built with an explicit counter and expanded as
  # ${dirs[@]+"${dirs[@]}"}: bash 3.2 treats a bare ${arr[@]} on an EMPTY array
  # as an unbound variable under `set -u`, which would abort the run on exactly
  # the repo this check most needs to report on — one with no test root at all.
  local dirs=()
  while IFS= read -r root; do
    [ -n "$root" ] || continue
    dirs[n]="$_adopt_repo_abs/$root"
    n=$((n + 1))
  done <<<"$_adopt_roots"

  if [ "$n" -eq 0 ]; then
    printf '0\n\n'
    return 0
  fi

  # Both pipelines swallow a non-zero status on purpose, and only in the
  # fail-CLOSED direction: grep exits 1 with no match and 2 on an unreadable
  # file, and both must read as "no annotation found here". Fewer annotations
  # can only make adoption look LESS complete.
  files="$(find ${dirs[@]+"${dirs[@]}"} -type f -not -path '*/.git/*' \
             -exec grep -lE "$_ADOPT_ANNOTATION" -- {} + 2>/dev/null \
           | wc -l | tr -d '[:space:]')" || files=""
  ids="$(find ${dirs[@]+"${dirs[@]}"} -type f -not -path '*/.git/*' \
           -exec grep -hoE "$_ADOPT_ANNOTATION" -- {} + 2>/dev/null \
         | grep -oE 'REQ-[0-9]+' | LC_ALL=C sort -u | tr '\n' ' ')" || ids=""

  case "${files:-}" in
    ''|*[!0-9]*) files=0 ;;
  esac

  printf '%s\n%s\n' "$files" "$ids"
  return 0
}

# -----------------------------------------------------------------------------
# --print-manifest — the regeneration aid. It resolves no posture and enforces
# nothing; it renders what the CURRENT annotations say, for a human to read and
# commit. `component` is deliberately omitted rather than guessed from the
# directory name: a worktree is named after its work item, and a manifest that
# silently claims the wrong component is worse than one that is incomplete.
# -----------------------------------------------------------------------------
if [ "$_adopt_mode" = "print-manifest" ]; then
  _adopt_read_manifest
  _adopt_collect_roots
  _adopt_scan_out="$(_adopt_scan)"
  _adopt_ids="$(printf '%s\n' "$_adopt_scan_out" | sed -n '2p')"
  jq -n \
    --arg roots "$(printf '%s' "$_adopt_roots" | tr '\n' ' ')" \
    --arg ids "$_adopt_ids" \
    '{ "//": "Generated by scripts/verify-requirement-adoption.sh --print-manifest. Add \"component\", review, and commit.",
       test_roots: ($roots | split(" ") | map(select(length > 0))),
       requirements: ($ids | split(" ") | map(select(length > 0) | {id: .})) }'
  exit 0
fi

# -----------------------------------------------------------------------------
# The posture. Severity comes from here and nowhere else.
# -----------------------------------------------------------------------------
[ -f "$_adopt_resolver" ] \
  || _adopt_stop "the governance resolver $(san_path "$_adopt_resolver") is missing — the adoption severity cannot be resolved"

_adopt_rc=0
_adopt_posture="$(bash "$_adopt_resolver" --repo "$_adopt_repo_abs" 2>"$_adopt_tmp")" || _adopt_rc=$?
if [ "$_adopt_rc" -ne 0 ]; then
  _adopt_stop "the governance posture of $(san_path "$_adopt_repo_abs") could not be resolved (governance-profile.sh exit $_adopt_rc): $(san "$(cat "$_adopt_tmp")")"
fi

# The resolver ANSWERED, checked explicitly: a delegate replaced by `exit 0`
# with empty output would otherwise hand back an empty severity, which the case
# below would have to interpret — and any interpretation of "no answer" is a
# guess about how governed a repo is.
_adopt_severity="$(jq -r '.dials.adoption.value // empty' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_severity=""
_adopt_severity_source="$(jq -r '.dials.adoption.source // empty' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_severity_source=""
_adopt_profile="$(jq -r '.profile // empty' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_profile=""
_adopt_rung="$(jq -r '.rung // empty' <<<"$_adopt_posture" 2>/dev/null)" || _adopt_rung=""

case "$_adopt_severity" in
  enforce|warn) ;;
  *) _adopt_stop "governance-profile.sh returned no 'adoption' dial for $(san_path "$_adopt_repo_abs") (got '$(san "$_adopt_severity")') — refusing to guess whether adoption is enforced" ;;
esac

# -----------------------------------------------------------------------------
# Run the check.
# -----------------------------------------------------------------------------
_adopt_read_manifest
_adopt_collect_roots

if [ -z "$(printf '%s' "$_adopt_roots" | tr -d '[:space:]')" ]; then
  _adopt_add_missing "requirement-annotated tests: no test root found (looked for $(printf '%s' "$_ADOPT_DEFAULT_ROOTS" | tr '\n' ' ')) — declare 'test_roots' in $(san_path "$_adopt_manifest")"
fi

_adopt_scan_out="$(_adopt_scan)"
_adopt_annotated_files="$(printf '%s\n' "$_adopt_scan_out" | sed -n '1p')"
_adopt_annotated_ids="$(printf '%s\n' "$_adopt_scan_out" | sed -n '2p')"

if [ "${_adopt_annotated_files:-0}" -eq 0 ]; then
  _adopt_add_missing "requirement-annotated tests: no test under the scanned root(s) carries a '@verifies REQ-NNN' annotation — nothing in this suite maps to a requirement"
fi

# Set comparisons, done on sorted id lists. Both id sets have already been
# constrained to REQ-<digits> — by the manifest's `\AREQ-[0-9]+\z` check and by
# the scan's own grep — so neither can carry a separator or a control character
# into `comm`, and the re-grep below is the belt that keeps it true if either
# source is ever loosened.
#
# LC_ALL=C on BOTH the sort and the comm. comm silently produces nonsense when
# its inputs are not sorted the way IT collates, and a locale that ignores
# punctuation orders 'REQ-1' against 'REQ-10' differently from the C locale —
# which would make requirements appear and disappear from these sets depending
# on the operator's environment.
_adopt_declared_ids=''
if [ "$_adopt_manifest_usable" = true ]; then
  _adopt_declared_ids="$(jq -r '.requirements[].id' "$_adopt_manifest" \
    | grep -E '^REQ-[0-9]+$' | LC_ALL=C sort -u)" || _adopt_declared_ids=""
fi
_adopt_annotated_list="$(printf '%s' "$_adopt_annotated_ids" | tr ' ' '\n' \
  | grep -E '^REQ-[0-9]+$' | LC_ALL=C sort -u)" || _adopt_annotated_list=""

printf '%s\n' "$_adopt_declared_ids" | grep -E '^REQ-[0-9]+$' >"${_adopt_tmp}.declared" || true
printf '%s\n' "$_adopt_annotated_list" | grep -E '^REQ-[0-9]+$' >"${_adopt_tmp}.annotated" || true

_adopt_unmapped="$(LC_ALL=C comm -23 "${_adopt_tmp}.declared" "${_adopt_tmp}.annotated")"
_adopt_undeclared="$(LC_ALL=C comm -13 "${_adopt_tmp}.declared" "${_adopt_tmp}.annotated")"

_adopt_unmapped_json="$(printf '%s\n' "$_adopt_unmapped" | jq -Rn '[inputs | select(length > 0)]')"
_adopt_undeclared_json="$(printf '%s\n' "$_adopt_undeclared" | jq -Rn '[inputs | select(length > 0)]')"

_adopt_declared_n="$(wc -l <"${_adopt_tmp}.declared" | tr -d '[:space:]')"
_adopt_annotated_n="$(wc -l <"${_adopt_tmp}.annotated" | tr -d '[:space:]')"

_adopt_missing_n="$(jq -r 'length' <<<"$_adopt_missing")"
_adopt_unmapped_n="$(jq -r 'length' <<<"$_adopt_unmapped_json")"
_adopt_undeclared_n="$(jq -r 'length' <<<"$_adopt_undeclared_json")"

_adopt_adopted=false
if [ "$_adopt_missing_n" -eq 0 ] && [ "$_adopt_unmapped_n" -eq 0 ] && [ "$_adopt_undeclared_n" -eq 0 ]; then
  _adopt_adopted=true
fi

_adopt_enforced=false
if [ "$_adopt_severity" = "enforce" ]; then
  _adopt_enforced=true
fi

_adopt_roots_json="$(printf '%s' "$_adopt_roots" | jq -Rn '[inputs | select(length > 0)]')"

jq -n \
  --arg repo "$_adopt_repo_abs" \
  --arg manifest "$_adopt_manifest" \
  --arg adoption "$_adopt_severity" \
  --arg adoption_source "$_adopt_severity_source" \
  --arg profile "$_adopt_profile" \
  --arg rung "$_adopt_rung" \
  --argjson manifest_present "$_adopt_manifest_present" \
  --argjson manifest_usable "$_adopt_manifest_usable" \
  --argjson roots_declared "$_adopt_roots_declared" \
  --argjson test_roots "$_adopt_roots_json" \
  --argjson annotated_test_count "${_adopt_annotated_files:-0}" \
  --argjson declared_requirement_count "${_adopt_declared_n:-0}" \
  --argjson annotated_requirement_count "${_adopt_annotated_n:-0}" \
  --argjson unmapped_requirements "$_adopt_unmapped_json" \
  --argjson undeclared_requirements "$_adopt_undeclared_json" \
  --argjson missing "$_adopt_missing" \
  --argjson adopted "$_adopt_adopted" \
  --argjson enforced "$_adopt_enforced" \
  '{ repo: $repo,
     manifest: $manifest,
     adoption: $adoption,
     adoption_source: $adoption_source,
     profile: $profile,
     rung: $rung,
     manifest_present: $manifest_present,
     manifest_usable: $manifest_usable,
     test_roots: $test_roots,
     test_roots_declared: $roots_declared,
     annotated_test_count: $annotated_test_count,
     declared_requirement_count: $declared_requirement_count,
     annotated_requirement_count: $annotated_requirement_count,
     unmapped_requirements: $unmapped_requirements,
     undeclared_requirements: $undeclared_requirements,
     missing: $missing,
     adopted: $adopted,
     enforced: $enforced }'

if [ "$_adopt_adopted" = true ]; then
  _adopt_say "$(san_path "$_adopt_repo_abs"): ${_adopt_declared_n} requirement(s) declared, all proven by annotated tests (${_adopt_annotated_files} file(s))"
  exit 0
fi

# Name what is absent. This is the half of the behaviour that makes a refusal
# actionable rather than an obstacle: an operator must be able to read the
# message and know which artifact to produce.
# Each message's UNTRUSTED parts were bounded by san()/san_path() when the
# finding was added, so this loop only strips control characters (_adopt_say
# does that) and does NOT re-bound: truncating the assembled line to 80
# characters would cut off the very path an operator has to go and create.
while IFS= read -r _adopt_line; do
  [ -n "$_adopt_line" ] || continue
  _adopt_say "  - $_adopt_line"
done < <(jq -r '.[]' <<<"$_adopt_missing")

if [ "$_adopt_unmapped_n" -gt 0 ]; then
  _adopt_say "  - ${_adopt_unmapped_n} declared requirement(s) that no test verifies: $(san "$(printf '%s' "$_adopt_unmapped" | tr '\n' ' ')")"
fi
if [ "$_adopt_undeclared_n" -gt 0 ]; then
  _adopt_say "  - ${_adopt_undeclared_n} requirement(s) annotated in tests but absent from the manifest (the manifest has gone stale): $(san "$(printf '%s' "$_adopt_undeclared" | tr '\n' ' ')")"
fi

if [ "$_adopt_severity" = "warn" ]; then
  _adopt_say "adoption is INCOMPLETE, and the resolved posture is adoption=warn ('$(san "$_adopt_profile")', rung $(san "$_adopt_rung")) — announced, not refused. This is the declared adoption phase; it is a rung somebody renews, not one a repo quietly stays on."
  exit 0
fi

_adopt_say "adoption is INCOMPLETE and the resolved posture is adoption=enforce ('$(san "$_adopt_profile")', rung $(san "$_adopt_rung")) — the governed work is REFUSED"
_adopt_say "regenerate a starting manifest with: bash scripts/verify-requirement-adoption.sh --repo <dir> --print-manifest"
exit 3
