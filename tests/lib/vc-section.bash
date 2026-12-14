#!/usr/bin/env bash
# tests/lib/vc-section.bash — AB#926
# DEFERRED: AB#1108 (R1, R2, R3, R6, weak-pass-control-narrowed, partial-conversion-no-followup)
#
# Run ONE named section of scripts/validate-config.sh against a fixture, not
# the whole linter. The whole linter takes tens of seconds; most sections take
# under a second, the heaviest a few. A test that checks one section's verdict on a mutated
# fixture runs that section through this helper, and each converted file keeps
# at least one test that runs the whole script, as the control that the
# section still runs inside it and the final verdict agrees.
#
# Usage, from a *.bats file:
#   load '../lib/vc-section'
#   run vc_section "$FIXTURE_ROOT" "home/CLAUDE.md line cap"
#   # $status is the section's verdict (0 pass, 1 fail); the last output line
#   # is "verdict: fail=<0|1>", printed only when the section ran to its end.
#
# What it runs, under the `bash` on PATH, with the caller's environment (so
# REQ_BATS_DIR=... run vc_section ... reaches the section):
#   1. the preamble: every line of the script before its first top-level
#      section marker (set -uo pipefail, ROOT and the cd into it, VC_SECTIONS,
#      the jq-neutral wrapper, the fail counter, CLAUDE_MD_MAX_LINES). Two
#      things are rewritten: the ROOT= line sets ROOT to the fixture root,
#      and every "${BASH_SOURCE[0]}" (VC_SECTIONS, --help) reads the script
#      below, so VC_SECTIONS lists every section of it, as in a full run.
#   2. the named section: from its `echo "== <name> =="` line to the line
#      before the next top-level marker; the last section runs to the script's
#      final `exit "$fail"`, which is dropped.
#   3. `echo "verdict: fail=$fail"` and `exit "$fail"`.
# The script is the working-tree scripts/validate-config.sh beside this file
# (../../scripts/validate-config.sh), never a copy in the fixture; so
# falsify.sh reverting that file reaches every section run.
# VC_SECTION_SCRIPT=<path> names another script instead; it exists for the
# helper's own tests (tests/harness/ab-926-vc-section.bats), which need a
# script with a duplicated section. Inside bats, a cut is kept in
# BATS_FILE_TMPDIR for the rest of the file, keyed on the script's bytes and
# the name (cksum), so a changed or reverted script is cut afresh.
#
# The seam is HERE, in the tests: the gate script gains no skip or
# only-this-section switch, because a partial-run flag on a gate is a bypass
# surface.
#
# Names are an ALLOWLIST: the name must be the text between `echo "== ` and
# ` =="` of exactly one marker line, at any indentation (the anchor
# VC_SECTIONS uses). It refuses, with exit 2 and a message on stderr, and
# runs nothing, when:
#   - no marker carries the name (unknown);
#   - two or more do (ambiguous);
#   - the one that does is indented, i.e. nested inside another section's
#     code (the "Board port: ..." checks inside "Board port: contract
#     document"): cutting it out would cut a block in half;
#   - the script has not exactly one ROOT= line before its first top-level
#     marker, or, for the last section, no final `exit "$fail"` line;
#   - the fixture root is not a directory, or an argument is missing.
#
# A SECTION THAT READS STATE AN EARLIER SECTION SETS cannot run alone: it
# calls a function, or reads a variable, that the code above its marker
# defines (an earlier section, or lines written just above its own marker,
# which belong to the section before it), and on its own it dies of "command
# not found" or an unbound variable, or prints something else. Such a section
# stays on the full-script path (or on a bespoke seam that cuts its
# dependency along). These are every such section on the shipped tree, one
# `dependent:` line each (the exact name), with what it reads:
#   dependent: Transitional root settings.json mirrors the base
#       base, set by "Shipped settings (home/settings.base.json)".
#   dependent: Process profiles
#       json_file_valid, defined by "JSON".
#   dependent: Portable config: no project-specific issue refs
#       PORTABLE_PATHS, set just above its marker, in "Skill frontmatter".
#   dependent: Portable config: no single-stack assumptions
#       PORTABLE_PATHS, likewise.
#   dependent: README component inventory (generated)
#       render_components, defined by "README agent tree (superseded by the
#       generated inventory)".
#   dependent: Test-name TAP-comment contract (record-verification.sh parser)
#       req_bats_dir, set by "Test-name @verifies contract (record-
#       verification.sh parser)".
#   dependent: No template-less mktemp in scripts/, home/ or tests/ (AB#869)
#       mktemp_gate_verdict, defined just above its marker.
#   dependent: Board config carries no credential
#       forge_cred_vars, set by "Forge config carries no credential".
#   dependent: security.md claims trace to evidence (AB#662)
#       gfc_rows, gfc_check_row and FALSIFICATION_BASELINE, from "Enforcement
#       gates carry a falsification artifact (REQ-543)"; its tests keep the
#       bespoke seam in
#       tests/requirements/ab-662-security-claim-traceability.bats, which cuts
#       that reader along.
# The list is checked against the shipped tree by
# tests/harness/ab-926-vc-section.bats, which runs every top-level section
# both ways and requires that the ones listed here, and only those, print
# something other than their lines in a full run. A dependency only a mutated
# fixture reaches (a branch the shipped tree never takes) is not found by that
# check (unenforced). Such a dependency does not always fail loudly: a missing
# function inside an `if` takes the else branch, and a test asserting that
# branch's FAIL line would pass for the wrong reason. So a converted file keeps
# one full-script test as its control, and a section should be converted only
# after its tests have been run both ways once.
#
# Consumers: bash 3.2 and 5, and the bats version the verification bar pins.
# AB#908 (validate-config to Python) keeps this contract: run one named gate
# against a fixture.

vc_section() {
  if [ "$#" -ne 2 ] || [ -z "$1" ] || [ -z "$2" ]; then
    echo 'vc_section: usage: vc_section <fixture-root> "<section name>"' >&2
    return 2
  fi
  local root="$1" name="$2" src script rc key c1 s1 c2 s2 rest cache=""
  if [ ! -d "$root" ]; then
    echo "vc_section: fixture root '$root' is not a directory" >&2
    return 2
  fi
  src="${VC_SECTION_SCRIPT:-${_VC_SECTION_LIB_DIR}/../../scripts/validate-config.sh}"
  if [ ! -f "$src" ]; then
    echo "vc_section: no script at '$src'" >&2
    return 2
  fi
  # Inside bats, a cut is kept for the rest of the file, keyed on the
  # script's bytes and the name (cksum of both): a test file runs the same
  # section many times, and an edited or reverted script (falsify.sh) is a
  # new key, so it is cut afresh. Only a cut that succeeded is kept; a
  # refused name is judged again on every call.
  if [ -n "${BATS_FILE_TMPDIR:-}" ] && [ -d "$BATS_FILE_TMPDIR" ]; then
    key="$(cksum "$src" /dev/stdin <<<"$name")" || key=""
    read -r c1 s1 rest <<<"${key%%$'\n'*}"
    read -r c2 s2 rest <<<"${key#*$'\n'}"
    if [ -n "$key" ] && [ -n "$s1" ] && [ -n "$s2" ]; then
      cache="$BATS_FILE_TMPDIR/vc-section.$c1-$s1-$c2-$s2.sh"
      if [ -f "$cache" ]; then
        rc=0
        VC_SECTION_ROOT="$root" VC_SECTION_SRC="$src" bash "$cache" || rc=$?
        return "$rc"
      fi
    fi
  fi
  # A cut that will be kept is written beside its cache entry, so the mv
  # below is a rename in one directory.
  if [ -n "$cache" ]; then
    script="$(mktemp "$BATS_FILE_TMPDIR/vc-section-cut.XXXXXX")" || return 2
  else
    script="$(mktemp "${BATS_TEST_TMPDIR:-${TMPDIR:-/tmp}}/vc-section-cut.XXXXXX")" || return 2
  fi

  # One awk pass: find the markers, judge the name, print the cut script.
  # Exit 2 unknown, 3 ambiguous, 4 nested, 5 the script's shape is not the
  # one this cut assumes. LC_ALL=C so every awk reads bytes.
  VCS_NAME="$name" LC_ALL=C awk '
    { L[NR] = $0 }
    END {
      want = ENVIRON["VCS_NAME"]
      first = 0; hits = 0; hit = 0; nested = 0; nt = 0
      for (i = 1; i <= NR; i++) {
        s = L[i]
        if (s !~ /^[ \t]*echo "== .* =="$/) continue
        top = (s ~ /^echo /)
        if (top) { T[++nt] = i; if (!first) first = i }
        t = s; sub(/^[ \t]*echo "== /, "", t); sub(/ =="$/, "", t)
        if (t == want) { hits++; hit = i; nested = !top }
      }
      if (hits == 0) { print "vc_section: no section named \"" want "\"" > "/dev/stderr"; exit 2 }
      if (hits > 1) { print "vc_section: " hits " sections are named \"" want "\"; refusing an ambiguous name" > "/dev/stderr"; exit 3 }
      if (nested) { print "vc_section: section \"" want "\" (line " hit ") is nested inside another section; run the section that encloses it" > "/dev/stderr"; exit 4 }
      # The body: to the line before the next top-level marker, or, for the
      # last section, to the line before the final exit "$fail".
      end = 0
      for (k = 1; k <= nt; k++) if (T[k] > hit) { end = T[k] - 1; break }
      if (!end) {
        for (end = NR; end > hit && L[end] ~ /^[ \t]*$/; end--) ;
        if (L[end] != "exit \"$fail\"") { print "vc_section: the script does not end in exit \"$fail\"" > "/dev/stderr"; exit 5 }
        end--
      }
      # The preamble, with ROOT and BASH_SOURCE pointed at the fixture and the script.
      roots = 0
      for (i = 1; i < first; i++) {
        s = L[i]
        if (s ~ /^ROOT=/) { roots++; print "ROOT=\"$(cd \"$VC_SECTION_ROOT\" && pwd)\""; continue }
        out = ""
        while ((p = index(s, "${BASH_SOURCE[0]}")) > 0) { out = out substr(s, 1, p - 1) "${VC_SECTION_SRC}"; s = substr(s, p + 17) }
        print out s
      }
      if (roots != 1) { print "vc_section: the preamble has " roots " ROOT= lines, not one" > "/dev/stderr"; exit 5 }
      for (i = hit; i <= end; i++) print L[i]
      print "echo \"verdict: fail=$fail\""
      print "exit \"$fail\""
    }
  ' "$src" >"$script"
  rc=$?
  if [ "$rc" -ne 0 ]; then
    rm -f "$script"
    case "$rc" in
      2|3|4|5) ;;
      *) echo "vc_section: could not cut '$name' out of '$src' (awk exit $rc)" >&2 ;;
    esac
    return 2
  fi
  # A rename in one directory is atomic, so a concurrent test of the same file
  # reads the whole cut or none; two that cut the same key write the same bytes.
  if [ -n "$cache" ] && mv -f "$script" "$cache"; then script="$cache"; fi
  rc=0
  VC_SECTION_ROOT="$root" VC_SECTION_SRC="$src" bash "$script" || rc=$?
  [ "$script" = "$cache" ] || rm -f "$script"
  return "$rc"
}

# The directory of this file, read once when it is loaded (BASH_SOURCE is
# this file here); the default script is ../../scripts/validate-config.sh.
_VC_SECTION_LIB_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
