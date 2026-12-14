#!/usr/bin/env bats
# AB926 -- tests/lib/vc-section.bash runs ONE named section of
# scripts/validate-config.sh against a fixture.
#
# What is pinned here:
#   1. the cut: the preamble, the named section's own body and a verdict line
#      run, nothing from another section does, ROOT is the fixture root and
#      VC_SECTIONS still lists every section of the script; the last section
#      runs to the script's final exit and still prints its verdict; a cut
#      kept for the file is not reused once the script's bytes change;
#   2. the allowlist: an unknown name, a name two sections carry and a
#      section nested inside another are each refused, and nothing runs; so
#      are bad arguments and a script whose shape the cut assumes is not met;
#   3. the real script: every top-level section either prints, run alone on
#      the shipped tree, exactly the lines it prints in a full run, or is
#      listed as `dependent:` in the helper's header, and never both.
# 1 and 2 use a small synthetic script (VC_SECTION_SCRIPT), so they run in
# milliseconds; 3 is the one test that runs the whole linter.
#
# This is test tooling, not a demonstration of any Requirement's behaviour, so
# this file carries no requirement tag (the ab-NNN-*.bats convention).

REPO_ROOT="$(cd "${BATS_TEST_DIRNAME}/../.." && pwd)"
VC="${REPO_ROOT}/scripts/validate-config.sh"
USAGE='vc_section: usage: vc_section <fixture-root> "<section name>"'
load '../lib/vc-section'

setup() {
  T="$(cd -P "$BATS_TEST_TMPDIR" && pwd)"
  FX="$T/fx"
  mkdir -p "$FX" "$T/vc/scripts"
  SYN="$T/vc/scripts/validate-config.sh"
  # A synthetic linter with the real one's preamble shape: Beta judges the
  # fixture, "Beta nested" is a marker inside Beta's code (line 15), Gamma is
  # the last section and runs to the final exit.
  # shellcheck disable=SC2016  # the synthetic script's text, expanded when it runs
  {
    printf '%s\n' '#!/usr/bin/env bash' 'set -uo pipefail' \
      'ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"' \
      'VC_SECTIONS="$(sed -nE '"'"'s/^[[:space:]]*echo "== (.*) =="$/\1/p'"'"' "${BASH_SOURCE[0]}")"' \
      'cd "$ROOT" || exit 1' 'fail=0' 'echo "preamble ran"' \
      'echo "== Alpha =="' 'echo "alpha ran"' \
      'echo "== Beta =="' 'echo "beta root=$ROOT pwd=$(pwd -P)"' \
      'printf "beta sections=%s\n" "$(printf "%s" "$VC_SECTIONS" | tr "\n" ",")"' \
      'if [ -f marker ]; then echo "ok:   marker"; else echo "FAIL: no marker"; fail=1; fi' \
      'if true; then' '  echo "== Beta nested =="' 'fi' \
      'echo "== Gamma =="' 'echo "gamma ran"' '' 'exit "$fail"'
  } >"$SYN"
}

# lines_of -- one line per argument, for an exact comparison with $output.
lines_of() { printf '%s\n' "$@"; }

# refused WANT -- the last run was refused with exit 2 and printed exactly
# WANT (its one stderr line), so nothing of the script ran.
refused() {
  if [ "$status" -ne 2 ] || [ "$output" != "$1" ]; then
    printf 'want a refusal (exit 2) printing exactly\n  %s\ngot (status %s):\n%s\n' "$1" "$status" "$output" >&2
    return 1
  fi
}

@test "AB926 a named section runs alone: the preamble, its own body and the verdict, with ROOT at the fixture" {
  VC_SECTION_SCRIPT="$SYN" run vc_section "$FX" "Beta"
  [ "$status" -eq 1 ]
  [ "$output" = "$(lines_of 'preamble ran' '== Beta ==' "beta root=$FX pwd=$FX" \
    'beta sections=Alpha,Beta,Beta nested,Gamma' 'FAIL: no marker' '== Beta nested ==' 'verdict: fail=1')" ]

  touch "$FX/marker"
  VC_SECTION_SCRIPT="$SYN" run vc_section "$FX" "Beta"
  [ "$status" -eq 0 ]
  [ "${lines[4]}" = 'ok:   marker' ]
  [ "${lines[${#lines[@]}-1]}" = 'verdict: fail=0' ]
  if grep -qE 'alpha ran|gamma ran' <<<"$output"; then return 1; fi
}

@test "AB926 the last section runs to the script's final exit and still prints its verdict" {
  VC_SECTION_SCRIPT="$SYN" run vc_section "$FX" "Gamma"
  [ "$status" -eq 0 ]
  [ "$output" = "$(lines_of 'preamble ran' '== Gamma ==' 'gamma ran' 'verdict: fail=0')" ]
}

@test "AB926 a kept cut is never run for a script that has changed since, so a reverted section is what runs" {
  VC_SECTION_SCRIPT="$SYN" run vc_section "$FX" "Beta"
  [ "${lines[4]}" = 'FAIL: no marker' ]
  ls "$BATS_FILE_TMPDIR"/vc-section.*.sh >/dev/null
  # The same length, other bytes: a key on size alone would miss it.
  sed 's/FAIL: no marker/FAIL: no mArker/' "$SYN" >"$SYN.tmp" && mv "$SYN.tmp" "$SYN"
  VC_SECTION_SCRIPT="$SYN" run vc_section "$FX" "Beta"
  [ "$status" -eq 1 ]
  [ "${lines[4]}" = 'FAIL: no mArker' ]
}

@test "AB926 the helper runs the same under the host /bin/bash (bash 3.2 on macOS)" {
  [ -x /bin/bash ] || skip "no /bin/bash on this host"
  # shellcheck disable=SC2016  # expanded by the child shell
  run /bin/bash -c '. "$1"; VC_SECTION_SCRIPT="$2" vc_section "$3" Beta' _ \
    "${REPO_ROOT}/tests/lib/vc-section.bash" "$SYN" "$FX"
  [ "$status" -eq 1 ]
  [ "$output" = "$(lines_of 'preamble ran' '== Beta ==' "beta root=$FX pwd=$FX" \
    'beta sections=Alpha,Beta,Beta nested,Gamma' 'FAIL: no marker' '== Beta nested ==' 'verdict: fail=1')" ]
}

@test "AB926 an unknown section name is refused and nothing runs" {
  local n
  for n in 'No such section' 'home/CLAUDE.md line' '== home/CLAUDE.md line cap ==' 'home/claude.md line cap' \
           ' home/CLAUDE.md line cap'; do
    run vc_section "$REPO_ROOT" "$n"
    refused "vc_section: no section named \"$n\""
  done
}

@test "AB926 a name two sections carry is refused as ambiguous and nothing runs" {
  awk '/^echo "== Gamma =="$/ { print "echo \"== Alpha ==\""; print "echo \"second alpha ran\"" } { print }' \
    "$SYN" >"$T/dup.sh"
  [ "$(grep -cxF 'echo "== Alpha =="' "$T/dup.sh")" -eq 2 ]
  VC_SECTION_SCRIPT="$T/dup.sh" run vc_section "$FX" "Alpha"
  refused 'vc_section: 2 sections are named "Alpha"; refusing an ambiguous name'
}

@test "AB926 a section nested inside another section's code is refused and nothing runs" {
  VC_SECTION_SCRIPT="$SYN" run vc_section "$FX" "Beta nested"
  refused 'vc_section: section "Beta nested" (line 15) is nested inside another section; run the section that encloses it'
  # The real script has such sections: the board-port checks inside
  # "Board port: contract document".
  run vc_section "$REPO_ROOT" "Board port: adapter declarations"
  [ "$status" -eq 2 ]
  grep -qxE 'vc_section: section "Board port: adapter declarations" \(line [0-9]+\) is nested inside another section; run the section that encloses it' <<<"$output"
}

@test "AB926 bad arguments, a fixture root that is not a directory and a missing script are refused" {
  run vc_section
  refused "$USAGE"
  run vc_section "$FX"
  refused "$USAGE"
  run vc_section "$FX" ""
  refused "$USAGE"
  run vc_section "$FX" Beta extra
  refused "$USAGE"
  run vc_section "$T/absent" "home/CLAUDE.md line cap"
  refused "vc_section: fixture root '$T/absent' is not a directory"
  VC_SECTION_SCRIPT="$T/absent.sh" run vc_section "$FX" Beta
  refused "vc_section: no script at '$T/absent.sh'"
}

@test "AB926 a script without one ROOT line before its first section, or without its final exit, is refused" {
  grep -v '^ROOT=' "$SYN" >"$T/noroot.sh"
  VC_SECTION_SCRIPT="$T/noroot.sh" run vc_section "$FX" Beta
  refused 'vc_section: the preamble has 0 ROOT= lines, not one'
  { grep '^ROOT=' "$SYN"; cat "$SYN"; } >"$T/tworoot.sh"
  VC_SECTION_SCRIPT="$T/tworoot.sh" run vc_section "$FX" Beta
  refused 'vc_section: the preamble has 2 ROOT= lines, not one'
  sed '$d' "$SYN" >"$T/noexit.sh"
  VC_SECTION_SCRIPT="$T/noexit.sh" run vc_section "$FX" Gamma
  # shellcheck disable=SC2016  # the literal text of the message
  refused 'vc_section: the script does not end in exit "$fail"'
  # A section that is not the last needs no final exit.
  VC_SECTION_SCRIPT="$T/noexit.sh" run vc_section "$FX" Alpha
  [ "$status" -eq 0 ]
  [ "$output" = "$(lines_of 'preamble ran' '== Alpha ==' 'alpha ran' 'verdict: fail=0')" ]
}

@test "AB926 every top-level section run alone prints its full-run lines, unless the helper lists it as dependent" {
  local names deps n want got full bad=""
  names="$(sed -nE 's/^echo "== (.*) =="$/\1/p' "$VC")"
  deps="$(sed -nE 's/^#   dependent: (.*)$/\1/p' "${REPO_ROOT}/tests/lib/vc-section.bash")"
  [ "$(grep -c . <<<"$names")" -gt 30 ]
  [ "$(grep -c . <<<"$deps")" -gt 0 ]
  # Every listed name is a real top-level section (no stale entry).
  while IFS= read -r n; do
    grep -qxF -- "$n" <<<"$names" || bad="$bad"$'\n'"listed as dependent but not a top-level section: $n"
  done <<<"$deps"

  # A name is source text inside double quotes; the header a run prints is
  # that text with its \$, \" and \` escapes undone (one name has a \$).
  local heads="" h
  while IFS= read -r n; do
    h="${n//\\\$/\$}"; h="${h//\\\"/\"}"; h="${h//\\\`/\`}"
    heads="$heads== $h =="$'\n'
  done <<<"$names"

  run bash "$VC"
  [ "$status" -eq 0 ]
  full="$output"
  while IFS= read -r n; do
    h="${n//\\\$/\$}"; h="${h//\\\"/\"}"; h="${h//\\\`/\`}"
    # The full run's lines for section n: its header to the next TOP-LEVEL
    # header (a nested header's lines belong to the section around it).
    want="$(VCS_H="== $h ==" VCS_ALL="$heads" awk '
      BEGIN { k = split(ENVIRON["VCS_ALL"], a, "\n"); for (i = 1; i <= k; i++) if (a[i] != "") top[a[i]] = 1 }
      $0 == ENVIRON["VCS_H"] { on = 1; print; next }
      on && ($0 in top) { exit }
      on' <<<"$full")"
    [ -n "$want" ] || bad="$bad"$'\n'"no lines for this section in the full run: $n"
    run vc_section "$REPO_ROOT" "$n"
    got="$(sed '$d' <<<"$output")"
    if grep -qxF -- "$n" <<<"$deps"; then
      if [ "$status" -eq 0 ] && [ "${lines[${#lines[@]}-1]}" = 'verdict: fail=0' ] && [ "$got" = "$want" ]; then
        bad="$bad"$'\n'"listed as dependent but runs alone exactly as in a full run: $n"
      fi
    elif [ "$status" -ne 0 ] || [ "${lines[${#lines[@]}-1]}" != 'verdict: fail=0' ] || [ "$got" != "$want" ]; then
      printf '%s\n' "$want" >"$T/want"
      printf '%s\n' "$got" >"$T/got"
      bad="$bad"$'\n'"not listed as dependent but runs alone differently (status $status): $n"$'\n'"$(diff "$T/want" "$T/got" | head -n 6)"
    fi
  done <<<"$names"
  [ -z "$bad" ] || { printf '%s\n' "$bad" >&2; return 1; }
}
