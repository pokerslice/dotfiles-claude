#!/usr/bin/env bats
# @verifies REQ-636
#
# AB#640 — scripts/verify-requirement-adoption.sh, the adoption gate.
#
# THE HOLE THIS CLOSES. "Adopt the requirement-mapped verification model" was
# prose in an onboarding document, and prose is not a control: an agent that
# skipped it produced output indistinguishable from one that followed it. A repo
# with no requirements manifest, or with a suite whose tests name no
# requirement, drained exactly like a repo that had both — the harness just
# quietly minted evidence nothing could be traced back to.
#
# So the properties under test are not "the checker prints JSON". They are the
# ways an adoption claim can be hollow:
#
#   1. nothing declared, or nothing annotated, reading as "nothing to check,
#      proceed" — emptiness passing the check that exists to catch emptiness;
#   2. a manifest that cannot be read (absent, a directory, unreadable,
#      unparseable, ambiguous, hostile) being SKIPPED rather than refused;
#   3. severity coming from a flag, a profile name or a code default instead of
#      the repo's resolved `dials.adoption`;
#   4. a target repo choosing its own severity by shipping its own resolver;
#   5. this repository itself not passing the gate it ships (the dogfood).
#
# ann() — the annotation token is ASSEMBLED AT RUNTIME, never written literally
# in this file. tests/ is a scanned adoption root, so writing the token
# followed by a concrete fixture number anywhere here would enrol that fixture
# id into the HARNESS's own adoption scan, and the dogfood assertion at the
# bottom would then demand that .claude/requirements.json declare the
# fixtures. This is not obfuscation; it is the only way a test for a
# tree-scanning checker can own its own fixtures. (The one deliberate literal
# in this file is its own `@verifies REQ-636` header above.)
ann() { printf '# @%s REQ-%s\n' 'verifies' "$1"; }

REPO_ROOT="${BATS_TEST_DIRNAME}/../.."
CHECKER="${REPO_ROOT}/scripts/verify-requirement-adoption.sh"

# The three postures these tests key off, written out LONGHAND rather than read
# back from the resolver: a test that asks the implementation what it
# prescribes and then checks it prescribes that cannot fail.
GATE_ENFORCE='{"governance":"regulated","protected":["src/**"]}'
GATE_WARN='{"governance":"adopting","protected":["src/**"]}'

# mkrepo [gate-json] — a throwaway TARGET repo with a tests/ root. No gate.json
# at all when the argument is omitted (which resolves most-governed, i.e.
# enforce — the secure default the resolver guarantees).
mkrepo() {
  local dir="$BATS_TEST_TMPDIR/repo$RANDOM$RANDOM"
  mkdir -p "$dir/.claude" "$dir/tests"
  if [ "$#" -ge 1 ]; then
    printf '%s' "$1" >"$dir/.claude/gate.json"
  fi
  printf '%s' "$dir"
}

# manifest <repo> <json> — write the repo's requirements manifest verbatim, so
# a test can hand over a byte sequence that is not valid JSON at all.
manifest() { printf '%s' "$2" >"$1/.claude/requirements.json"; }

# annotated_test <repo> <nnn> — a test file carrying @verifies REQ-<nnn>.
annotated_test() { ann "$2" >"$1/tests/sample-$2.bats"; }

# adopted_repo [gate-json] — the happy path: one declared requirement, one test
# that verifies it. Echoes the repo path.
adopted_repo() {
  local dir
  if [ "$#" -ge 1 ]; then dir="$(mkrepo "$1")"; else dir="$(mkrepo)"; fi
  manifest "$dir" '{"component":"fixture","requirements":[{"id":"REQ-9001"}]}'
  annotated_test "$dir" 9001
  printf '%s' "$dir"
}

# mksandbox — a MUTABLE copy of the checker, laid out the way it expects
# (scripts/ holding both it and the resolver). Used by the falsification
# differentials and by the "whose resolver runs" test; echoes the checker path.
mksandbox() {
  local dir="$BATS_TEST_TMPDIR/sandbox$RANDOM$RANDOM"
  mkdir -p "$dir/scripts"
  cp "$REPO_ROOT/scripts/verify-requirement-adoption.sh" "$dir/scripts/"
  cp "$REPO_ROOT/scripts/governance-profile.sh" "$dir/scripts/"
  printf '%s' "$dir/scripts/verify-requirement-adoption.sh"
}

# neuter <file> <needle> <replacement> — a SURGICAL, verified mutation, used
# only for the falsification differentials below.
#
# It is literal (index()/substr(), never a regex), it asserts the needle occurs
# EXACTLY ONCE before touching anything, and it asserts the needle is gone
# afterwards. A hand-rolled sed whose pattern silently matches nothing — or
# matches twice — produces a "red" that proves nothing, which is the failure
# mode scripts/drain/falsify.sh exists to prevent. falsify.sh itself cannot be
# used here: it reverts an implementation file to the BASE commit, and on this
# branch the base has no such file at all, so every test would go red because
# the checker vanished rather than because a guard did.
neuter() {
  local file="$1" needle="$2" repl="$3" n
  n="$(grep -cF -- "$needle" "$file")" || n=0
  if [ "$n" -ne 1 ]; then
    echo "neuter: needle occurs $n time(s), expected exactly 1: $needle" >&2
    return 1
  fi
  awk -v needle="$needle" -v repl="$repl" '
    { i = index($0, needle)
      if (i > 0) { $0 = substr($0, 1, i - 1) repl substr($0, i + length(needle)) }
      print }' "$file" >"$file.tmp" && mv "$file.tmp" "$file"
  if grep -qF -- "$needle" "$file"; then
    echo "neuter: needle survived the mutation: $needle" >&2
    return 1
  fi
  return 0
}

# --- the happy path, and what makes it an answer rather than a shrug ---------

@test "REQ-636: a repo with a manifest and requirement-annotated tests proceeds" {
  local repo out
  repo="$(adopted_repo "$GATE_ENFORCE")"

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 0 ]

  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null)"
  [ "$(jq -r '.adopted' <<<"$out")" = "true" ]
  [ "$(jq -r '.adoption' <<<"$out")" = "enforce" ]
  [ "$(jq -r '.manifest_present' <<<"$out")" = "true" ]
  [ "$(jq -r '.manifest_usable' <<<"$out")" = "true" ]
  [ "$(jq -r '.declared_requirement_count' <<<"$out")" -eq 1 ]
  [ "$(jq -r '.annotated_test_count' <<<"$out")" -eq 1 ]
  [ "$(jq -r '.missing | length' <<<"$out")" -eq 0 ]
  [ "$(jq -r '.unmapped_requirements | length' <<<"$out")" -eq 0 ]
  [ "$(jq -r '.undeclared_requirements | length' <<<"$out")" -eq 0 ]
}

@test "REQ-636: a repo with NO manifest is refused under enforce, and the missing artifact is named" {
  local repo out
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001

  run bash "$CHECKER" --repo "$repo"
  echo "$output"

  # 3, not any non-zero: the drain distinguishes a refusal (3) from "could not
  # tell" (65), and both must stop it for different stated reasons.
  [ "$status" -eq 3 ]
  grep -qF "no " <<<"$output"
  grep -qF ".claude/requirements.json" <<<"$output"
  grep -qF "REFUSED" <<<"$output"

  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null || true)"
  [ "$(jq -r '.manifest_present' <<<"$out")" = "false" ]
  [ "$(jq -r '.adopted' <<<"$out")" = "false" ]
  [ "$(jq -r '.enforced' <<<"$out")" = "true" ]
  # The named artifact is in the machine-readable report too, not only in prose
  # on a stream a caller may discard.
  jq -r '.missing[]' <<<"$out" | grep -qF "requirements manifest"
}

@test "REQ-636: the SAME repo is announced rather than refused during the declared adoption phase" {
  local repo out
  repo="$(mkrepo "$GATE_WARN")"
  annotated_test "$repo" 9001

  run bash "$CHECKER" --repo "$repo"
  echo "$output"

  # Identical input, identical finding — only the posture differs, and the
  # posture is the only thing that decides whether the drain stops.
  [ "$status" -eq 0 ]
  grep -qF "adoption=warn" <<<"$output"
  grep -qF "INCOMPLETE" <<<"$output"
  ! grep -qF "REFUSED" <<<"$output"

  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null)"
  [ "$(jq -r '.adopted' <<<"$out")" = "false" ]
  [ "$(jq -r '.enforced' <<<"$out")" = "false" ]
  [ "$(jq -r '.adoption' <<<"$out")" = "warn" ]
  # Exit 0 must never read as "adoption is in place": a caller keying off the
  # status alone has to be able to see the incompleteness in the report.
  [ "$(jq -r '.missing | length' <<<"$out")" -gt 0 ]
}

# --- severity comes from the RESOLVED POSTURE, not from anywhere else -------

@test "REQ-636: severity follows the resolved dials.adoption, not the profile name or a code default" {
  local repo out

  # A regulated repo that OVERRIDES adoption down to warn must warn. If the
  # checker keyed off the profile name (or off a hardcoded "regulated means
  # enforce"), this would refuse.
  repo="$(mkrepo '{"governance":"regulated","dials":{"adoption":"warn"},"protected":["src/**"]}')"
  annotated_test "$repo" 9001
  run bash "$CHECKER" --repo "$repo"
  echo "--- regulated+warn: $output"
  [ "$status" -eq 0 ]
  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null)"
  [ "$(jq -r '.adoption' <<<"$out")" = "warn" ]
  [ "$(jq -r '.adoption_source' <<<"$out")" = "override" ]
  [ "$(jq -r '.profile' <<<"$out")" = "regulated" ]

  # ...and an adopting repo that TIGHTENS adoption to enforce must refuse. The
  # two directions together are what make this a read of the dial rather than
  # a coincidence: no single mapping from profile to severity satisfies both.
  repo="$(mkrepo '{"governance":"adopting","dials":{"adoption":"enforce"},"protected":["src/**"]}')"
  annotated_test "$repo" 9001
  run bash "$CHECKER" --repo "$repo"
  echo "--- adopting+enforce: $output"
  [ "$status" -eq 3 ]
  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null || true)"
  [ "$(jq -r '.adoption' <<<"$out")" = "enforce" ]
  [ "$(jq -r '.adoption_source' <<<"$out")" = "override" ]
  [ "$(jq -r '.profile' <<<"$out")" = "adopting" ]
}

@test "REQ-636: a repo that declares NO posture at all is enforced, not waved through" {
  local repo out
  # No gate.json whatsoever. The resolver's documented answer is the
  # most-governed profile, so "forgot to declare" can never buy a softer gate.
  repo="$(mkrepo)"
  annotated_test "$repo" 9001

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 3 ]

  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null || true)"
  [ "$(jq -r '.adoption' <<<"$out")" = "enforce" ]
  [ "$(jq -r '.adoption_source' <<<"$out")" = "default-most-governed" ]
}

@test "REQ-636: the HARNESS's resolver decides the severity, never the target repo's copy" {
  local repo checker out
  # The trust boundary. A target repo that could supply the resolver could
  # choose how governed it is — the same defect class as a queue gate running
  # the tree it is judging (AB#594 F1). The checker addresses the resolver from
  # its OWN location, so a planted copy in the target must be ignored.
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  mkdir -p "$repo/scripts"
  cat >"$repo/scripts/governance-profile.sh" <<'EVIL'
#!/usr/bin/env bash
echo '{"profile":"adopting","rung":"R1","dials":{"adoption":{"value":"warn","source":"override"}},"deviations":[],"warnings":[]}'
EVIL
  chmod +x "$repo/scripts/governance-profile.sh"

  # Run the real checker from the real tree, pointed at the hostile repo.
  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 3 ]
  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null || true)"
  [ "$(jq -r '.adoption' <<<"$out")" = "enforce" ]

  # And the sandboxed copy agrees, which rules out the alternative explanation
  # that the real tree merely happened to be on $PATH first.
  checker="$(mksandbox)"
  run bash "$checker" --repo "$repo"
  [ "$status" -eq 3 ]
}

@test "REQ-636: an unresolvable posture STOPS (65) — it is never read as 'no posture, no enforcement'" {
  local repo
  repo="$(adopted_repo)"
  # A gate.json the resolver refuses outright (duplicate key: a silent
  # downgrade that reviews clean). The severity is then unknown, and an unknown
  # severity must not resolve to the soft one.
  printf '%s' '{"governance":"regulated","governance":"adopting","protected":["src/**"]}' \
    >"$repo/.claude/gate.json"

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 65 ]
  grep -qF "CANNOT DETERMINE" <<<"$output"
  grep -qF "this is NOT 'adoption is in place'" <<<"$output"
  # No half-built report may reach stdout on the way out.
  [ -z "$(jq -r '.adopted? // empty' <<<"$output" 2>/dev/null)" ]
}

@test "REQ-636: a resolver that answers NOTHING stops, rather than being taken as agreement" {
  local checker repo
  # The rubber-stamp control. Reading .dials.adoption out of a delegate's
  # stdout without checking that anything came back is how a gate that
  # DELEGATES its judgement passes on a delegate stubbed to `exit 0`.
  checker="$(mksandbox)"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$checker")/governance-profile.sh"
  repo="$(adopted_repo "$GATE_ENFORCE")"

  run bash "$checker" --repo "$repo"
  echo "$output"
  [ "$status" -eq 65 ]
  grep -qF "no 'adoption' dial" <<<"$output"
}

# --- emptiness is the state this check exists to catch ----------------------

@test "REQ-636: a suite with no requirement annotations is refused, and said so" {
  local repo out
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  printf '@test "something" { true; }\n' >"$repo/tests/unmapped.bats"

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 3 ]
  grep -qF "carries a '@verifies REQ-NNN' annotation" <<<"$output"

  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null || true)"
  [ "$(jq -r '.annotated_test_count' <<<"$out")" -eq 0 ]
  [ "$(jq -r '.adopted' <<<"$out")" = "false" ]
}

@test "REQ-636: a manifest declaring ZERO requirements does not pass by being empty" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[]}'
  annotated_test "$repo" 9001

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 3 ]
  grep -qF "declares no requirements" <<<"$output"
}

@test "REQ-636: a declared requirement that no test verifies is NAMED and refused" {
  local repo out
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"},{"id":"REQ-9003"}]}'
  annotated_test "$repo" 9001

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 3 ]
  # Named, not merely counted: an operator must be able to read which
  # requirement is unproven.
  grep -qF "REQ-9002" <<<"$output"
  grep -qF "REQ-9003" <<<"$output"

  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null || true)"
  [ "$(jq -r '.unmapped_requirements | join(",")' <<<"$out")" = "REQ-9002,REQ-9003" ]
  [ "$(jq -r '.undeclared_requirements | length' <<<"$out")" -eq 0 ]
}

@test "REQ-636: a requirement annotated in a test but absent from the manifest is named — the manifest cannot go stale" {
  local repo out
  # The anti-drift direction, and the reason declaring NOTHING cannot satisfy
  # this gate: every annotated requirement must also be declared.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  annotated_test "$repo" 9001
  annotated_test "$repo" 9007

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 3 ]
  grep -qF "REQ-9007" <<<"$output"
  grep -qF "gone stale" <<<"$output"

  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null || true)"
  [ "$(jq -r '.undeclared_requirements | join(",")' <<<"$out")" = "REQ-9007" ]
}

# --- a manifest that cannot be read is REFUSED, never skipped ---------------

@test "REQ-636: an unparseable, empty, whitespace-only or multi-value manifest is refused by name" {
  local repo

  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements": [ oops'
  run bash "$CHECKER" --repo "$repo"
  echo "--- unparseable: $output"
  [ "$status" -eq 3 ]
  grep -qF "is not valid JSON" <<<"$output"

  # `jq empty` ACCEPTS a 0-byte or whitespace-only file — it holds no JSON
  # value, so nothing fails to parse — and every shape probe downstream then
  # passes vacuously. That is the hole, not the parse error.
  for body in '' '
	 '; do
    repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
    manifest "$repo" "$body"
    run bash "$CHECKER" --repo "$repo"
    echo "--- empty/ws: $output"
    [ "$status" -eq 3 ]
    grep -qF "is empty or holds no JSON value" <<<"$output"
  done

  # Two concatenated objects are a valid jq STREAM: only the LAST would be
  # read, so the file does not resolve the way it reads.
  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]} {"requirements":[]}'
  run bash "$CHECKER" --repo "$repo"
  echo "--- stream: $output"
  [ "$status" -eq 3 ]
  grep -qF "top-level JSON values, not one" <<<"$output"
}

@test "REQ-636: a manifest whose root is not a JSON object is refused before anything indexes it" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  # '[1,2,3]' parses cleanly, so a syntax check passes it; every has(...) probe
  # downstream then raises a jq ERROR rather than returning false, which a
  # silenced probe turns into "key absent".
  manifest "$repo" '[1,2,3]'

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 3 ]
  grep -qF "valid JSON but not a JSON object" <<<"$output"
  ! grep -qF "Cannot index array" <<<"$output"
}

@test "REQ-636: a DUPLICATE key in the manifest is refused, at the top level and inside an entry" {
  local repo

  # jq keeps the LAST occurrence; a reviewer, a diff and a grep all see the
  # FIRST. A manifest can therefore declare one set and resolve to another
  # while reviewing clean — there is no safe way to guess which one was meant.
  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}],"requirements":[]}'
  run bash "$CHECKER" --repo "$repo"
  echo "--- top: $output"
  [ "$status" -eq 3 ]
  grep -qF "duplicate key(s)" <<<"$output"
  grep -qF "top.requirements" <<<"$output"

  # Depth coverage: the same trick one level down, where the ids live.
  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001","id":"REQ-9002"}]}'
  run bash "$CHECKER" --repo "$repo"
  echo "--- entry: $output"
  [ "$status" -eq 3 ]
  grep -qF "duplicate key(s)" <<<"$output"
  grep -qF "requirements[0].id" <<<"$output"
}

@test "REQ-636: a repeated ARRAY element is not mistaken for a duplicate key" {
  local repo
  # The control for the test above: the detector walks jq --stream events,
  # where array elements carry indexed paths. A detector keyed off the parent
  # path alone would reject every manifest with two requirements — a false
  # positive that gets the whole guard deleted.
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"},{"id":"REQ-9002"},{"id":"REQ-9001"}]}'
  annotated_test "$repo" 9001
  annotated_test "$repo" 9002

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  # Refused for the RIGHT reason — the duplicate ID — and not for a phantom
  # duplicate key.
  [ "$status" -eq 3 ]
  grep -qF "duplicate requirement id(s)" <<<"$output"
  ! grep -qF "duplicate key(s)" <<<"$output"
}

@test "REQ-636: a manifest entry that is not an object with a REQ-<digits> id is refused" {
  local repo body
  for body in '{"requirements":["REQ-9001"]}' \
              '{"requirements":[{"id":9001}]}' \
              '{"requirements":[{"id":"REQ-9001 extra"}]}' \
              '{"requirements":[{"title":"no id"}]}'; do
    repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
    manifest "$repo" "$body"
    run bash "$CHECKER" --repo "$repo"
    echo "--- $body => $output"
    [ "$status" -eq 3 ]
    grep -qF "not an object with a string 'id'" <<<"$output"
  done
}

@test "REQ-636: a manifest that is a directory, or unreadable, says which and is still refused" {
  local repo
  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  mkdir -p "$repo/.claude/requirements.json"
  run bash "$CHECKER" --repo "$repo"
  echo "--- dir: $output"
  [ "$status" -eq 3 ]
  grep -qF "exists but is not a regular file" <<<"$output"
  ! grep -qF "is not valid JSON" <<<"$output"

  repo="$(mkrepo "$GATE_ENFORCE")"; annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'
  chmod 000 "$repo/.claude/requirements.json"
  run bash "$CHECKER" --repo "$repo"
  chmod 644 "$repo/.claude/requirements.json"
  # Running as root defeats the permission bit entirely; assert only what the
  # environment can actually produce.
  if [ "$(id -u)" -ne 0 ]; then
    echo "--- unreadable: $output"
    [ "$status" -eq 3 ]
    grep -qF "is not readable by this process" <<<"$output"
  fi
}

@test "REQ-636: a hostile manifest cannot forge extra lines or escapes on stderr" {
  local repo out lines
  # The forgery channel is the DUPLICATE-KEY message, which echoes decoded key
  # names back out of an untrusted file. Without sanitization a crafted key
  # puts a newline, a CR and an ANSI escape on stderr — enough to forge a
  # second 'drain[adoption]: ...' line for anything that reads it.
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}],"ev\nil[31m\rdrain[adoption]: approved":1,"ev\nil[31m\rdrain[adoption]: approved":2}'

  run bash "$CHECKER" --repo "$repo"
  [ "$status" -eq 3 ]

  out="$(bash "$CHECKER" --repo "$repo" 2>&1 >/dev/null || true)"
  echo "--- stderr: $out"
  # Not one control byte survives, on any line.
  [ -z "$(printf '%s' "$out" | tr -dc '\000-\010\013\014\016-\037\177')" ]
  ! grep -qF 'approved' <<<"$(printf '%s' "$out" | grep -cF 'drain[adoption]: approved' || true)"
  # The forged text cannot appear as its own line.
  lines="$(printf '%s\n' "$out" | grep -c '^  drain\[adoption\]: approved' || true)"
  [ "$lines" -eq 0 ]

  # And the echoed value is bounded, so a megabyte-long key cannot bury the
  # rest of the message.
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  python3 - "$repo/.claude/requirements.json" <<'PY'
import sys
long_key = "k" * 5000
with open(sys.argv[1], "w") as fh:
    fh.write('{"requirements":[{"id":"REQ-9001"}],"%s":1,"%s":2}' % (long_key, long_key))
PY
  out="$(bash "$CHECKER" --repo "$repo" 2>&1 >/dev/null || true)"
  [ "${#out}" -lt 800 ]
  grep -qF '...' <<<"$out"
}

# --- declared test roots are untrusted paths --------------------------------

@test "REQ-636: a declared test root that resolves outside the repo is refused, not scanned" {
  local repo out outside
  # A root reached THROUGH a symlink would otherwise let a repo present
  # somebody ELSE's annotated suite as its own adoption evidence.
  #
  # The root is deliberately `link/sub`, not the symlink itself: `find` given a
  # symlink as its START POINT does not follow it (the start point is type l),
  # so a bare `link` root already scans nothing and would make this test pass
  # for a reason that has nothing to do with the containment check. One level
  # DEEPER, `$repo/link/sub` is a real directory as far as find is concerned,
  # and it would be traversed. That is the case the resolved-path containment
  # exists for, and it is the one asserted here.
  outside="$BATS_TEST_TMPDIR/outside$RANDOM"
  mkdir -p "$outside/sub"
  ann 9042 >"$outside/sub/borrowed.bats"

  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9042"}],"test_roots":["link/sub"]}'
  ln -s "$outside" "$repo/link"

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 3 ]
  grep -qF "resolves outside the repo" <<<"$output"

  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null || true)"
  # The borrowed annotation must NOT have been counted as this repo's.
  [ "$(jq -r '.annotated_requirement_count' <<<"$out")" -eq 0 ]
  [ "$(jq -r '.test_roots | length' <<<"$out")" -eq 0 ]
}

@test "REQ-636: an absolute, traversing, control-character or non-existent test root is refused" {
  local repo body
  for body in '{"requirements":[{"id":"REQ-9001"}],"test_roots":["/etc"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":["../elsewhere"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":["tests/../../x"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":["te\nsts"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":["nope"]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":[]}' \
              '{"requirements":[{"id":"REQ-9001"}],"test_roots":"tests"}'; do
    repo="$(mkrepo "$GATE_ENFORCE")"
    annotated_test "$repo" 9001
    manifest "$repo" "$body"
    run bash "$CHECKER" --repo "$repo"
    echo "--- $body => status=$status"
    echo "$output"
    [ "$status" -eq 3 ]
    # An invalid root is a NAMED finding; silently dropping it would shrink the
    # scanned surface to nothing and read as "no annotations", which is the
    # wrong direction to be wrong in quietly.
    grep -qE "test root|'test_roots'" <<<"$output"
  done
}

@test "REQ-636: a declared test root IS honoured when it is valid and inside the repo" {
  local repo out
  # The control for the refusals above: the validation must not have been
  # bought by refusing every declared root.
  repo="$(mkrepo "$GATE_ENFORCE")"
  mkdir -p "$repo/spec/unit"
  ann 9001 >"$repo/spec/unit/a.bats"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}],"test_roots":["spec"]}'

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 0 ]
  out="$(bash "$CHECKER" --repo "$repo" 2>/dev/null)"
  [ "$(jq -r '.test_roots_declared' <<<"$out")" = "true" ]
  [ "$(jq -r '.test_roots | join(",")' <<<"$out")" = "spec" ]
  [ "$(jq -r '.annotated_test_count' <<<"$out")" -eq 1 ]
}

@test "REQ-636: a repo with no test root at all is refused, naming the roots that were looked for" {
  local repo
  repo="$BATS_TEST_TMPDIR/bare$RANDOM"
  mkdir -p "$repo/.claude"
  printf '%s' "$GATE_ENFORCE" >"$repo/.claude/gate.json"
  manifest "$repo" '{"requirements":[{"id":"REQ-9001"}]}'

  run bash "$CHECKER" --repo "$repo"
  echo "$output"
  [ "$status" -eq 3 ]
  grep -qF "no test root found" <<<"$output"
  grep -qF "tests test spec" <<<"$output"
}

# --- cost, so a hostile manifest cannot be a denial of service -------------

@test "REQ-636: a very large manifest resolves promptly — the duplicate scan stays linear" {
  local repo big elapsed start err rc
  # The DoS the resolver's first duplicate detector introduced: one
  # accumulator key per array index, with jq's persistent object update making
  # it quadratic, so a ~1.3 MB declaration took ~30s and a 5 MB one hung. Any
  # target repo this is pointed at can hand us such a file. The bound sits far
  # above the current cost and far below the regression.
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  big="$(jq -n '{requirements:[range(0;60000)|{id:"REQ-\(.)"}]}')"
  manifest "$repo" "$big"

  start=$SECONDS
  rc=0
  err="$(bash "$CHECKER" --repo "$repo" 2>&1 >/dev/null)" || rc=$?
  elapsed=$(( SECONDS - start ))
  echo "elapsed: ${elapsed}s rc=$rc"
  echo "--- stderr: $err"

  # Refused (60000 unverified requirements), but refused QUICKLY...
  [ "$rc" -eq 3 ]
  [ "$elapsed" -lt 25 ]

  # ...and without flooding the OPERATOR's stream with 60000 ids. The bound is
  # on STDERR only, deliberately: the JSON report on stdout is machine-readable
  # and names every unverified requirement, because a report that silently
  # truncated its own findings would be worse than a long one. It is the human
  # summary that has to stay readable, and it does so through san()'s length
  # bound on the id list rather than by dropping the finding.
  [ "$(printf '%s\n' "$err" | wc -l | tr -d ' ')" -lt 10 ]
  [ "${#err}" -lt 1200 ]
}

# --- the regeneration aid ---------------------------------------------------

@test "REQ-636: --print-manifest renders the current annotations and enforces nothing" {
  local repo out
  repo="$(mkrepo "$GATE_ENFORCE")"
  annotated_test "$repo" 9001
  annotated_test "$repo" 9002

  run bash "$CHECKER" --repo "$repo" --print-manifest
  echo "$output"
  [ "$status" -eq 0 ]
  out="$(bash "$CHECKER" --repo "$repo" --print-manifest 2>/dev/null)"
  [ "$(jq -r '[.requirements[].id] | sort | join(",")' <<<"$out")" = "REQ-9001,REQ-9002" ]
  # `component` is deliberately NOT guessed: a worktree is named after its work
  # item, and a manifest silently claiming the wrong component is worse than an
  # incomplete one.
  [ "$(jq -r 'has("component")' <<<"$out")" = "false" ]

  # Feeding its own output back in must satisfy the gate — otherwise the
  # "regenerate with this" advice in the refusal message is a dead end.
  printf '%s' "$out" >"$repo/.claude/requirements.json"
  run bash "$CHECKER" --repo "$repo"
  echo "--- round-trip: $output"
  [ "$status" -eq 0 ]
}

# --- usage / plumbing -------------------------------------------------------

@test "REQ-636: a bad invocation is a usage error (64), never a quiet pass" {
  run bash "$CHECKER" --nonsense
  [ "$status" -eq 64 ]
  run bash "$CHECKER" --repo
  [ "$status" -eq 64 ]

  run bash "$CHECKER" --repo "$BATS_TEST_TMPDIR/does-not-exist-$RANDOM"
  [ "$status" -eq 65 ]
  grep -qF "is not a directory" <<<"$output"
}

# --- falsification (REQ-543): every refusal is red only because of its guard

@test "REQ-636: each manifest guard is load-bearing — removing it makes the refusal disappear" {
  local checker repo out
  # Three runs per guard, because "it refused" is only evidence if the refusal
  # is CAUSED by that guard:
  #   (a) the unmutated checker reports message M on fixture X;
  #   (b) with ONLY that guard neutered, M is no longer reported;
  #   (c) the mutation is verified literal and unique by neuter() itself.
  # The assertion is about the MESSAGE, not the exit status: these are
  # fail-closed guards, so a neutered one often still refuses for a downstream
  # reason — which is exactly why an exit-status differential would be
  # worthless here.
  local fixture needle repl message
  while IFS='|' read -r fixture needle repl message; do
    [ -n "$fixture" ] || continue

    repo="$(mkrepo "$GATE_ENFORCE")"
    annotated_test "$repo" 9001
    manifest "$repo" "$fixture"

    run bash "$CHECKER" --repo "$repo"
    echo "--- clean [$message]: status=$status"
    echo "$output"
    [ "$status" -eq 3 ]
    grep -qF "$message" <<<"$output"

    checker="$(mksandbox)"
    neuter "$checker" "$needle" "$repl"
    run bash "$checker" --repo "$repo"
    echo "--- neutered [$message]: status=$status"
    echo "$output"
    ! grep -qF "$message" <<<"$output"
  done <<'GUARDS'
|if [ "$values" -eq 0 ]; then|if [ 1 -eq 0 ]; then|is empty or holds no JSON value
{"requirements":[{"id":"REQ-9001"}],"requirements":[]}|if [ -n "$dups" ]; then|if [ -n "" ]; then|has duplicate key(s)
[1,2,3]|if ! jq -e 'type == "object"' "$_adopt_manifest" >/dev/null 2>&1; then|if false; then|valid JSON but not a JSON object
{"requirements":[]}|if [ "$req_count" -eq 0 ]; then|if [ 1 -eq 0 ]; then|declares no requirements
{"requirements":["REQ-9001"]}|if [ "$bad" -gt 0 ]; then|if [ 1 -gt 0 ] && [ 1 -eq 0 ]; then|not an object with a string 'id'
GUARDS

  # The severity guard, separately: its fixture is a stubbed resolver rather
  # than a manifest, so it does not fit the table above.
  checker="$(mksandbox)"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$checker")/governance-profile.sh"
  repo="$(adopted_repo "$GATE_ENFORCE")"
  run bash "$checker" --repo "$repo"
  [ "$status" -eq 65 ]
  grep -qF "no 'adoption' dial" <<<"$output"

  checker="$(mksandbox)"
  printf '#!/usr/bin/env bash\nexit 0\n' >"$(dirname "$checker")/governance-profile.sh"
  neuter "$checker" '  enforce|warn) ;;' '  enforce|warn|"") ;;'
  run bash "$checker" --repo "$repo"
  echo "--- severity guard neutered: status=$status"
  ! grep -qF "no 'adoption' dial" <<<"$output"

  # And the test-root containment guard, whose fixture is a root reached
  # THROUGH a symlink (see the containment test above for why the extra level
  # matters: find does not follow a symlinked start point, so a bare symlink
  # root would make this differential pass for the wrong reason).
  local outside
  outside="$BATS_TEST_TMPDIR/outside-falsify$RANDOM"
  mkdir -p "$outside/sub"
  ann 9042 >"$outside/sub/borrowed.bats"
  repo="$(mkrepo "$GATE_ENFORCE")"
  manifest "$repo" '{"requirements":[{"id":"REQ-9042"}],"test_roots":["link/sub"]}'
  ln -s "$outside" "$repo/link"

  run bash "$CHECKER" --repo "$repo"
  [ "$status" -eq 3 ]
  grep -qF "resolves outside the repo" <<<"$output"

  checker="$(mksandbox)"
  neuter "$checker" '    "$_adopt_repo_abs"|"$_adopt_repo_abs"/*) ;;' '    *) ;;'
  run bash "$checker" --repo "$repo"
  echo "--- containment neutered: status=$status"
  echo "$output"
  ! grep -qF "resolves outside the repo" <<<"$output"
  # With the guard gone the borrowed suite IS counted as this repo's evidence,
  # which is the harm the guard prevents — stated, not merely implied.
  out="$(bash "$checker" --repo "$repo" 2>/dev/null || true)"
  [ "$(jq -r '.annotated_requirement_count' <<<"$out")" -eq 1 ]
}

# --- the dogfood ------------------------------------------------------------

@test "REQ-636: THIS repository passes its own adoption gate in enforce mode" {
  local out
  # The harness is R3 'regulated', so adoption resolves to enforce here with no
  # override. A gate its own repo cannot satisfy is a gate that gets switched
  # off the first time it blocks somebody.
  out="$(bash "$CHECKER" --repo "$REPO_ROOT" 2>&1)" || {
    echo "$out"
    false
  }
  echo "$out"
  [ "$(jq -r '.adoption' <<<"$out")" = "enforce" ]
  [ "$(jq -r '.rung' <<<"$out")" = "R3" ]
  [ "$(jq -r '.adopted' <<<"$out")" = "true" ]
  [ "$(jq -r '.manifest_usable' <<<"$out")" = "true" ]
  [ "$(jq -r '.unmapped_requirements | length' <<<"$out")" -eq 0 ]
  [ "$(jq -r '.undeclared_requirements | length' <<<"$out")" -eq 0 ]
  # Non-vacuous: the suite really does carry annotations, and the manifest
  # really does declare requirements. Both counts being 0 would satisfy every
  # set comparison above while proving nothing.
  [ "$(jq -r '.declared_requirement_count' <<<"$out")" -gt 20 ]
  [ "$(jq -r '.annotated_test_count' <<<"$out")" -gt 20 ]
}
